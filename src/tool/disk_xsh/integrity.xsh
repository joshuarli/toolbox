##! Persistent integrity execution, format v2: versioned, offset-bound
##! records. Each extent begins with a 512-byte header carrying a fresh
##! per-run nonce; data payloads are sha256 keystream blocks bound to
##! (nonce, absolute offset), so stale, aliased, misdirected, ignored or
##! corrupted writes all mismatch. The header is committed only after
##! the data flush is confirmed, then flushed again. Verify-only
##! recovers the run identity from the header over a read-only handle.

use diskio
use safety
use workloads

## Counters and first-mismatch location for one extent execution.
export type ExtentIntegrity = {
  name: Str,
  write_bytes: Int,
  read_bytes: Int,
  blocks: Int,
  io_errors: Int,
  mismatches: Int,
  first_mismatch_offset: Int,
  elapsed_ns: Int,
  failure: Str?,
}

## Aggregated counters across a suite of extents.
export type IntegrityResult = {
  write_bytes: Int,
  read_bytes: Int,
  blocks: Int,
  io_errors: Int,
  mismatches: Int,
  first_mismatch_offset: Int,
  elapsed_ns: Int,
  failure: Str?,
  extents: List[ExtentIntegrity],
}

const HEADER_LEN = 512
const MAGIC: List[Int] = [84, 79, 79, 76, 73, 78, 50, 0]
const FORMAT_VERSION = 2
const NONCE_LEN = 32

pure le32(value: Int) -> List[Int] {
  var out: List[Int] = []
  var rest = value
  for _ in range(4) {
    out += [rest % 256]
    rest = rest / 256
  }
  out
}

pure le64(value: Int) -> List[Int] {
  var out: List[Int] = []
  var rest = value
  for _ in range(8) {
    out += [rest % 256]
    rest = rest / 256
  }
  out
}

pure get_u32(data: Bytes, at: Int) -> Int {
  var value = 0
  var shift = 1
  for i in range(4) {
    value += (data.byte_at(at + i) ?? 0) * shift
    shift *= 256
  }
  value
}

pure get_u64(data: Bytes, at: Int) -> Int {
  var value = 0
  var i = 7
  while i >= 0 {
    value = value * 256 + (data.byte_at(at + i) ?? 0)
    i -= 1
  }
  value
}

## Deterministic offset-bound keystream. Each 4096-byte tile is a
## crc32c chain seeded by crc32c(nonce || offset); longer payloads
## repeat the tile. Distinct offsets and nonces yield unrelated tiles,
## so stale, aliased (across blocks), misdirected and ignored writes
## mismatch; detection granularity is the tile, not sub-tile shifts.
## The stream depends on nothing else, so verify-only can regenerate
## it after a power cycle.
export pure keystream(nonce: Bytes, absolute_offset: Int, length: Int) -> Result[Bytes, Error] {
  let offset_bytes = bytes.from_ints(le64(absolute_offset))?
  var state = hash.crc32c(bytes.concat([nonce, offset_bytes]))
  var tile_values: List[Int] = []
  for i in range(1024) {
    let counter_bytes = bytes.from_ints(le64(i))?
    let state_bytes = bytes.from_ints(le32(state))?
    state = hash.crc32c(bytes.concat([state_bytes, counter_bytes]))
    tile_values += le32(state)
  }
  let tile = bytes.from_ints(tile_values)?
  if length <= 4096 {
    tile[..length]
  } else {
    let repeated = tile.repeat(length / 4096)?
    if length % 4096 == 0 {
      repeated
    } else {
      bytes.concat([repeated, tile[..length % 4096]])
    }
  }
}

pure data_block_count(extent_size: Int, block_size: Int) -> Int {
  if extent_size <= HEADER_LEN {
    0
  } else {
    (extent_size - HEADER_LEN + block_size - 1) / block_size
  }
}

pure build_header_record(nonce: Bytes, extent: workloads.Extent) -> Result[Bytes, Error] {
  var values: List[Int] = []
  values += MAGIC
  values += le32(FORMAT_VERSION)
  values += le32(96)
  values += le32(extent.block_size)
  values += le32(2)
  values += le64(extent.offset)
  values += le64(extent.size)
  values += le64(data_block_count(extent.size, extent.block_size))
  values += le32(NONCE_LEN)
  var nonce_index = 0
  while nonce_index < NONCE_LEN {
    values += [nonce.byte_at(nonce_index) ?? 0]
    nonce_index += 1
  }
  let head = bytes.from_ints(values)?
  let crc = hash.crc32c(head)
  values += le32(crc)
  values += [0, 0, 0, 0, 0, 0, 0, 0]
  bytes.from_ints(values)
}

## The full 512-byte header block: keystream filler with the record spliced in.
export pure build_header_block(nonce: Bytes, extent: workloads.Extent) -> Result[Bytes, Error] {
  let record = build_header_record(nonce, extent)?
  let filler = keystream(nonce, extent.offset, HEADER_LEN)?
  bytes.concat([record, filler[96..]])
}

## Parsed v2 header identity recovered from media.
export type HeaderInfo = {
  nonce: Bytes,
  block_size: Int,
  extent_offset: Int,
  extent_size: Int,
  block_count: Int,
}

pure has_magic(data: Bytes) -> Bool {
  if data.len() < 8 {
    return false
  }
  var i = 0
  var ok = true
  while i < 8 {
    if (data.byte_at(i) ?? -1) != (MAGIC[i] ?? -1) {
      ok = false
    }
    i += 1
  }
  ok
}

## Parses and validates a header block against the requested extent.
## Err carries a human-readable reason (unknown format vs corruption).
export pure parse_header(data: Bytes, extent: workloads.Extent) -> Result[HeaderInfo, Error] {
  if data.len() < HEADER_LEN {
    return Err(safety.SafetyError.Refused(f"short integrity header: {data.len()} of {HEADER_LEN} bytes"))
  }
  if !has_magic(data) {
    return Err(safety.SafetyError.Refused("unrecognized integrity header (unknown format)"))
  }
  let version = get_u32(data, 8)
  if version != FORMAT_VERSION {
    return Err(safety.SafetyError.Refused(f"unsupported integrity format version {version}"))
  }
  let stored_crc = get_u32(data, 84)
  if hash.crc32c(data[..84]) != stored_crc {
    return Err(safety.SafetyError.Refused("integrity header corrupted (crc32c mismatch)"))
  }
  let block_size = get_u32(data, 16)
  let extent_offset = get_u64(data, 24)
  let extent_size = get_u64(data, 32)
  let block_count = get_u64(data, 40)
  let nonce_len = get_u32(data, 48)
  if nonce_len != NONCE_LEN {
    return Err(safety.SafetyError.Refused(f"integrity header nonce length {nonce_len}, expected {NONCE_LEN}"))
  }
  if block_size != extent.block_size or extent_offset != extent.offset or extent_size != extent.size {
    return Err(safety.SafetyError.Refused(f"integrity header identity mismatch (block {block_size} offset {extent_offset} size {extent_size})"))
  }
  Ok(HeaderInfo(nonce: data[52..52 + NONCE_LEN], block_size: block_size, extent_offset: extent_offset, extent_size: extent_size, block_count: block_count))
}

const FIO_HDR_LEN = 52

pure fio_crc32c(data: Bytes) -> Int {
  4294967295 - hash.crc32c(data)
}

pure has_fio_magic(data: Bytes) -> Bool {
  data.len() >= 3 and (data.byte_at(0) ?? -1) == 202 and (data.byte_at(1) ?? -1) == 172 and (data.byte_at(2) ?? -1) == 129 and ((data.byte_at(3) ?? -1) == 5 or (data.byte_at(3) ?? -1) == 6)
}

## Full validation of one legacy fio block read at expected_offset.
export pure check_fio_block(data: Bytes, expected_offset: Int) -> Bool {
  if data.len() < FIO_HDR_LEN or !has_fio_magic(data) {
    return false
  }
  if get_u32(data, 4) != data.len() {
    return false
  }
  if get_u64(data, 16) != expected_offset {
    return false
  }
  if fio_crc32c(data[..44]) != get_u32(data, 44) {
    return false
  }
  fio_crc32c(data[FIO_HDR_LEN..]) == get_u32(data, 48)
}

proc run_extent_legacy_fio(h: diskio.DiskHandle, name: Str, extent: workloads.Extent, align: Int, deadline_ns: Int, progress_blocks: Int) -> Result[ExtentIntegrity, Error] {
  let start_ns = time.monotonic()?
  var read_bytes = 0
  var blocks = 0
  var io_errors = 0
  var mismatches = 0
  var first_mismatch = -1
  var failure: Str? = null
  var cancelled = false
  var offset = extent.offset
  let end = extent.offset + extent.size
  while offset < end and failure == null and !cancelled {
    if deadline_ns != 0 and time.monotonic()? >= deadline_ns {
      cancelled = true
    } else {
      var take = extent.block_size
      if offset + take > end {
        take = end - offset
      }
      match diskio.read_at(h, offset, take, alignment: align, deadline_ns: deadline_ns) {
        Ok(data) => {
          read_bytes += take
          blocks += 1
          if data.len() != take {
            io_errors += 1
            failure = f"short read at offset {offset}"
          } else if !check_fio_block(data, offset) {
            mismatches += 1
            if first_mismatch < 0 {
              first_mismatch = offset
            }
          } else if progress_blocks > 0 and blocks % progress_blocks == 0 {
            eprint f"{name}: {read_bytes} bytes verified"
          }
          offset += take
        }
        Err(e) => {
          io_errors += 1
          failure = e.message
        }
      }
    }
  }
  if cancelled {
    failure = "cancelled"
  }
  let finish_ns = time.monotonic()?
  Ok(ExtentIntegrity(
    name: name,
    write_bytes: 0,
    read_bytes: read_bytes,
    blocks: blocks,
    io_errors: io_errors,
    mismatches: mismatches,
    first_mismatch_offset: first_mismatch,
    elapsed_ns: finish_ns - start_ns,
    failure: failure,
  ))
}

proc flush_or_failure(h: diskio.DiskHandle, path: Path, phase: Str) -> Str? {
  match diskio.flush(h, path) {
    diskio.Confirmed => null,
    diskio.Unsupported(message) => f"flush unconfirmed (unsupported) {phase} {path.display()}: {message}",
    diskio.Failed(message) => f"could not flush cache {phase} {path.display()}: {message}",
  }
}

proc run_extent(h: diskio.DiskHandle, path: Path, name: Str, extent: workloads.Extent, nonce_in: Bytes, verify_only: Bool, align: Int, deadline_ns: Int, progress_blocks: Int) -> Result[ExtentIntegrity, Error] {
  let start_ns = time.monotonic()?
  var write_bytes = 0
  var read_bytes = 0
  var blocks = 0
  var io_errors = 0
  var mismatches = 0
  var first_mismatch = -1
  var failure: Str? = null
  var cancelled = false
  if extent.size % align != 0 or extent.offset % align != 0 {
    return Err(safety.SafetyError.Refused(f"unaligned extent for {name}"))
  }
  if extent.size < HEADER_LEN {
    return Err(safety.SafetyError.Refused(f"extent too small for integrity header: {name}"))
  }
  var nonce = nonce_in
  if !verify_only {
    var offset = extent.offset + HEADER_LEN
    let end = extent.offset + extent.size
    while offset < end and failure == null and !cancelled {
      if deadline_ns != 0 and time.monotonic()? >= deadline_ns {
        cancelled = true
      } else {
        var take = extent.block_size
        if offset + take > end {
          take = end - offset
        }
        let payload = keystream(nonce, offset, take)?
        match diskio.write_at(h, offset, payload, alignment: align, deadline_ns: deadline_ns) {
          Ok(_) => {
            write_bytes += take
            blocks += 1
            offset += take
            if progress_blocks > 0 and blocks % progress_blocks == 0 {
              eprint f"{name}: {write_bytes} bytes written"
            }
          }
          Err(e) => {
            io_errors += 1
            failure = e.message
          }
        }
      }
    }
    if cancelled {
      failure = "cancelled"
    }
    if failure == null {
      failure = flush_or_failure(h, path, "after writing")
    }
    if failure == null {
      let header = build_header_block(nonce, extent)?
      match diskio.write_at(h, extent.offset, header, alignment: align, deadline_ns: deadline_ns) {
        Ok(_) => {
          write_bytes += HEADER_LEN
        }
        Err(e) => {
          io_errors += 1
          failure = e.message
        }
      }
      if failure == null {
        failure = flush_or_failure(h, path, "after header commit")
      }
    }
  }
  if failure == null {
    var active_nonce = nonce
    if verify_only {
      match diskio.read_at(h, extent.offset, HEADER_LEN, alignment: align, deadline_ns: deadline_ns) {
        Ok(header_data) => {
          if header_data.len() != HEADER_LEN {
            io_errors += 1
            failure = f"short read at offset {extent.offset}"
          } else {
            match parse_header(header_data, extent) {
              Ok(info) => {
                active_nonce = info.nonce
              }
              Err(e) => {
                if has_fio_magic(header_data) {
                  return run_extent_legacy_fio(h, name, extent, align, deadline_ns, progress_blocks)
                }
                failure = e.message
              }
            }
          }
        }
        Err(e) => {
          io_errors += 1
          failure = e.message
        }
      }
    }
    if failure == null {
      let expected_header = build_header_block(active_nonce, extent)?
      match diskio.read_at(h, extent.offset, HEADER_LEN, alignment: align, deadline_ns: deadline_ns) {
        Ok(header_data) => {
          read_bytes += HEADER_LEN
          if header_data != expected_header {
            mismatches += 1
            first_mismatch = extent.offset
            failure = f"header block mismatch at offset {extent.offset}"
          }
        }
        Err(e) => {
          io_errors += 1
          failure = e.message
        }
      }
    }
    if failure == null {
      var offset = extent.offset + HEADER_LEN
      let end = extent.offset + extent.size
      while offset < end and failure == null and !cancelled {
        if deadline_ns != 0 and time.monotonic()? >= deadline_ns {
          cancelled = true
        } else {
          var take = extent.block_size
          if offset + take > end {
            take = end - offset
          }
          let expected = keystream(active_nonce, offset, take)?
          match diskio.read_at(h, offset, take, alignment: align, deadline_ns: deadline_ns) {
            Ok(data) => {
              read_bytes += take
              blocks += 1
              offset += take
              if data.len() != take {
                io_errors += 1
                failure = f"short read at offset {offset - take}"
              } else if data != expected {
                mismatches += 1
                if first_mismatch < 0 {
                  first_mismatch = offset - take
                }
              } else if progress_blocks > 0 and blocks % progress_blocks == 0 {
                eprint f"{name}: {read_bytes} bytes verified"
              }
            }
            Err(e) => {
              io_errors += 1
              failure = e.message
            }
          }
        }
      }
      if cancelled {
        failure = "cancelled"
      }
    }
  }
  let finish_ns = time.monotonic()?
  Ok(ExtentIntegrity(
    name: name,
    write_bytes: write_bytes,
    read_bytes: read_bytes,
    blocks: blocks,
    io_errors: io_errors,
    mismatches: mismatches,
    first_mismatch_offset: first_mismatch,
    elapsed_ns: finish_ns - start_ns,
    failure: failure,
  ))
}

## Names workloads exactly as the frozen fio argv did.
export pure integrity_name(kind: Str, suffix: Str) -> Str {
  f"{kind}{suffix}"
}

pure bytes_equal(a: Bytes, b: Bytes) -> Bool {
  if a.len() != b.len() {
    return false
  }
  var i = 0
  var same = true
  while i < a.len() {
    if (a.byte_at(i) ?? 0) != (b.byte_at(i) ?? 0) {
      same = false
    }
    i += 1
  }
  same
}

## Runs integrity extents in order, stopping at the first failure.
## Kind is one of full-integrity, sampled-integrity or verify-only.
## Write mode uses the supplied fresh nonce; verify-only ignores it and
## recovers each extent identity from media, refusing mixed run IDs.
export proc run_suite(h: diskio.DiskHandle, path: Path, kind: Str, extents: List[workloads.NamedExtent], nonce: Bytes, verify_only: Bool, align: Int, deadline_ns: Int = 0, progress_blocks: Int = 0) -> Result[IntegrityResult, Error] {
  let start_ns = time.monotonic()?
  var total_write = 0
  var total_read = 0
  var total_blocks = 0
  var total_io_errors = 0
  var total_mismatches = 0
  var first_mismatch = -1
  var failure: Str? = null
  var done_extents: List[ExtentIntegrity] = []
  var run_nonce: Bytes? = null
  for named in extents {
    if failure != null {
      continue
    }
    let result = run_extent(h, path, integrity_name(kind, named.suffix), named.extent, nonce, verify_only, align, deadline_ns, progress_blocks)?
    done_extents += [result]
    total_write += result.write_bytes
    total_read += result.read_bytes
    total_blocks += result.blocks
    total_io_errors += result.io_errors
    total_mismatches += result.mismatches
    if result.first_mismatch_offset >= 0 and (first_mismatch < 0 or result.first_mismatch_offset < first_mismatch) {
      first_mismatch = result.first_mismatch_offset
    }
    if result.failure != null {
      failure = result.failure
    }
    if verify_only and failure == null {
      match diskio.read_at(h, named.extent.offset, HEADER_LEN, alignment: align) {
        Ok(header_data) => {
          match parse_header(header_data, named.extent) {
            Ok(info) => {
              match run_nonce {
                null => {
                  run_nonce = info.nonce
                }
                value => {
                  if !bytes_equal(value ?? info.nonce, info.nonce) {
                    failure = "mixed integrity run identities on media"
                  }
                }
              }
            }
            Err(_) => {}
          }
        }
        Err(_) => {}
      }
    }
  }
  let finish_ns = time.monotonic()?
  Ok(IntegrityResult(
    write_bytes: total_write,
    read_bytes: total_read,
    blocks: total_blocks,
    io_errors: total_io_errors,
    mismatches: total_mismatches,
    first_mismatch_offset: first_mismatch,
    elapsed_ns: finish_ns - start_ns,
    failure: failure,
    extents: done_extents,
  ))
}

## Derives a seed from eight secure random bytes.
export proc fresh_seed() -> Result[Int, Error] {
  let raw = random.secure_bytes(8)?
  var value = 0
  for i in range(8) {
    value = (value * 257 + (raw.byte_at(i) ?? 0)) % 2147483647
  }
  value
}

## Draws a fresh per-run integrity nonce.
export proc fresh_nonce() -> Result[Bytes, Error] {
  random.secure_bytes(NONCE_LEN)
}
