##! Positioned and direct I/O over regular files and raw descriptors.
##! Regular files use the owned FsFile handle; block devices use a raw
##! descriptor behind seek plus bounded reads and writes. Direct handles
##! are opened with the runtime direct flag and every request is checked
##! against the caller's alignment before any host call, so an unaligned
##! request fails instead of silently falling back to buffered I/O.

## Failures detected by this module before a host call is issued.
export error IoError = Misaligned(message: Str) | Cancelled(message: Str) | Unsupported(message: Str)

## An open disk handle: an owned regular file or a caller-closed descriptor.
export enum DiskHandle { File(FsFile), Fd(Int) }

## Device and inode identity read from the open handle, never the path.
export type FileIdentity = {dev: Int, ino: Int}

## Opens a regular file through the owned FsFile handle.
export proc open_regular(path: Path, writable: Bool, create: Bool) -> Result[DiskHandle, Error] {
  let f = fs.open_file(path, writable: writable, create: create)?
  Ok(File(f))
}

## Opens any path as a raw descriptor. Direct sets the direct open flag;
## the runtime moves direct transfers through an aligned buffer.
export proc open_raw(path: Path, writable: Bool, direct: Bool) -> Result[DiskHandle, Error] {
  var flags: List[Str] = []
  if direct {
    flags += ["direct"]
  }
  let fd = unix.open_fd(path, write: writable, flags: flags)?
  Ok(Fd(fd))
}

pure check_bounds(offset: Int, length: Int) -> Result[Unit, Error] {
  if offset < 0 or length < 0 {
    return Err(IoError.Unsupported("negative offset or length"))
  }
  Ok()
}

## Rejects offsets and lengths that are not multiples of the alignment.
export pure check_aligned(offset: Int, length: Int, alignment: Int) -> Result[Unit, Error] {
  if alignment <= 0 {
    return Err(IoError.Unsupported(f"invalid alignment {alignment}"))
  }
  let bounds = check_bounds(offset, length)
  match bounds {
    Err(e) => Err(e),
    Ok(_) => {
      if offset % alignment != 0 {
        return Err(IoError.Misaligned(f"offset {offset} is not {alignment}-byte aligned"))
      }
      if length % alignment != 0 {
        return Err(IoError.Misaligned(f"length {length} is not {alignment}-byte aligned"))
      }
      Ok()
    }
  }
}

proc check_deadline(deadline_ns: Int) -> Result[Unit, Error] {
  if deadline_ns == 0 {
    return Ok()
  }
  if deadline_ns < 0 {
    return Err(IoError.Cancelled("deadline exceeded"))
  }
  let now = time.monotonic()?
  if now >= deadline_ns {
    return Err(IoError.Cancelled("deadline exceeded"))
  }
  Ok()
}

const CHUNK = 1048576

## Reads up to length bytes at offset. Short results happen only at end
## of file on regular files; raw-descriptor reads loop over short reads.
## A positive alignment rejects unaligned requests before any host call.
export proc read_at(h: DiskHandle, offset: Int, length: Int, alignment: Int = 0, deadline_ns: Int = 0) -> Result[Bytes, Error] {
  check_bounds(offset, length)?
  if alignment > 0 {
    check_aligned(offset, length, alignment)?
  }
  match h {
    File(f) => {
      check_deadline(deadline_ns)?
      f.read_at(offset, length)
    }
    Fd(fd) => {
      let _ = unix.seek_fd(fd, offset)?
      var chunks: List[Bytes] = []
      var remaining = length
      var done = false
      while remaining > 0 and !done {
        check_deadline(deadline_ns)?
        let want = if remaining < CHUNK { remaining } else { CHUNK }
        let data = unix.read_fd(fd, want)?
        if data.len() == 0 {
          done = true
        } else {
          chunks += [data]
          remaining -= data.len()
        }
      }
      bytes.concat(chunks)
    }
  }
}

## Writes all data at offset and returns the byte count. Raw-descriptor
## writes loop over short writes; a zero-progress write is an error.
export proc write_at(h: DiskHandle, offset: Int, data: Bytes, alignment: Int = 0, deadline_ns: Int = 0) -> Result[Int, Error] {
  check_bounds(offset, data.len())?
  if alignment > 0 {
    check_aligned(offset, data.len(), alignment)?
  }
  match h {
    File(f) => {
      check_deadline(deadline_ns)?
      f.write_at(offset, data)?
      data.len()
    }
    Fd(fd) => {
      let _ = unix.seek_fd(fd, offset)?
      var pos = 0
      while pos < data.len() {
        check_deadline(deadline_ns)?
        let n = unix.write_fd(fd, data[pos..])?
        if n <= 0 {
          return Err(IoError.Unsupported(f"write made no progress at offset {offset + pos}"))
        }
        pos += n
      }
      pos
    }
  }
}

## Typed durability outcome of one flush attempt. Only Confirmed is
## persistence evidence; Unsupported and Failed must never be reported
## as a successful flush.
export enum FlushOutcome { Confirmed, Unsupported(Str), Failed(Str) }

## Classifies a host flush refusal. Device nodes reject sync ioctls with
## ENOTTY/EINVAL/EOPNOTSUPP; those mean persistence is unconfirmed, not
## success. The same refusal on a regular path is a plain failure.
export pure classify_flush_error(message: Str, is_device: Bool) -> FlushOutcome {
  if is_device and ("Inappropriate ioctl" in message or "Invalid argument" in message or "Operation not supported by device" in message or "Not a tty" in message or "Operation not supported" in message) {
    Unsupported(message)
  } else {
    Failed(message)
  }
}

## Flushes written data toward stable storage and reports the typed
## outcome. Regular files sync through their descriptor or path; raw
## descriptors flush by path (blockdev flush on Linux, fsync elsewhere,
## guarded device-cache ioctl once xsh#1817 lands). Local errors (stat)
## surface as Failed, never as success.
export proc flush(h: DiskHandle, path: Path) -> FlushOutcome {
  let is_device = path.display().starts_with("/dev/")
  match h {
    File(f) => {
      match f.sync() {
        Ok(_) => Confirmed,
        Err(e) => classify_flush_error(e.message, is_device),
      }
    }
    Fd(fd) => {
      match unix.fd_stat(fd) {
        Err(e) => Failed(e.message),
        Ok(st) => {
          if st.kind == "file" {
            match fs.fsync(path) {
              Ok(_) => Confirmed,
              Err(e) => classify_flush_error(e.message, is_device),
            }
          } else {
            match system.uname() {
              Err(e) => Failed(e.message),
              Ok(uname) => {
                if uname.sysname == "Linux" {
                  match linux.blockdev_flush(path) {
                    Ok(_) => Confirmed,
                    Err(e) => classify_flush_error(e.message, true),
                  }
                } else {
                  match fs.fsync(path) {
                    Ok(_) => Confirmed,
                    Err(e) => classify_flush_error(e.message, true),
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

## Reads the current size from the open handle.
export proc size(h: DiskHandle) -> Result[Int, Error] {
  match h {
    File(f) => f.size(),
    Fd(fd) => {
      let st = unix.fd_stat(fd)?
      st.size
    }
  }
}

## Reads device and inode identity from the open handle.
export proc identity(h: DiskHandle) -> Result[FileIdentity, Error] {
  match h {
    File(f) => {
      let id = f.identity()?
      FileIdentity(dev: id.dev, ino: id.ino)
    }
    Fd(fd) => {
      let st = unix.fd_stat(fd)?
      FileIdentity(dev: st.dev, ino: st.ino)
    }
  }
}

## Closes the handle. A closed raw descriptor must not be reused: its
## number may be recycled by a later open, so callers drop it here.
export proc close(h: DiskHandle) -> Result[Unit, Error] {
  match h {
    File(f) => f.close(),
    Fd(fd) => unix.close_fd(fd),
  }
}
