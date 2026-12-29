##! Persistent integrity execution: CRC32C-bound deterministic payloads
##! written, flushed, then read back and compared block by block. The
##! pattern depends only on seed, absolute offset and index, so a later
##! verify-only run regenerates identical expectations.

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

pure seed_byte(seed: Int, offset: Int) -> Int {
  var value = (seed + offset) % 256
  if value < 0 {
    value += 256
  }
  value
}

## Builds the deterministic payload for one block at an absolute offset.
export pure pattern_block(seed: Int, offset: Int, block_size: Int) -> Result[Bytes, Error] {
  var cycle_values: List[Int] = []
  let base = seed_byte(seed, offset)
  for i in range(256) {
    cycle_values += [(base + i * 31) % 256]
  }
  let cycle = bytes.from_ints(cycle_values)?
  let repeated = cycle.repeat(block_size / 256)?
  bytes.concat([repeated, cycle[..block_size % 256]])
}

pure block_crc(seed: Int, offset: Int, block_size: Int) -> Result[Int, Error] {
  let payload = pattern_block(seed, offset, block_size)?
  hash.crc32c(payload)
}

proc run_extent(h: diskio.DiskHandle, path: Path, name: Str, extent: workloads.Extent, seed: Int, verify_only: Bool, align: Int, deadline_ns: Int, progress_blocks: Int) -> Result[ExtentIntegrity, Error] {
  let start_ns = time.monotonic()?
  var crcs: List[Int] = []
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
  if !verify_only {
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
        let payload = pattern_block(seed, offset, take)?
        crcs += [hash.crc32c(payload)]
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
      match diskio.flush(h, path) {
        diskio.Confirmed => {}
        diskio.Unsupported(message) => {
          failure = f"flush unconfirmed (unsupported) after writing {path.display()}: {message}"
        }
        diskio.Failed(message) => {
          failure = f"could not flush cache after writing {path.display()}: {message}"
        }
      }
    }
  }
  if failure == null {
    blocks = 0
    var offset = extent.offset
    let end = extent.offset + extent.size
    var index = 0
    while offset < end and failure == null and !cancelled {
      if deadline_ns != 0 and time.monotonic()? >= deadline_ns {
        cancelled = true
      } else {
        var take = extent.block_size
        if offset + take > end {
          take = end - offset
        }
        let expected = if verify_only { block_crc(seed, offset, take)? } else { crcs[index] }
        match diskio.read_at(h, offset, take, alignment: align, deadline_ns: deadline_ns) {
          Ok(data) => {
            if data.len() != take {
              io_errors += 1
              failure = f"short read at offset {offset}"
            } else if hash.crc32c(data) != expected {
              mismatches += 1
              if first_mismatch < 0 {
                first_mismatch = offset
              }
              read_bytes += take
              blocks += 1
              offset += take
              index += 1
            } else {
              read_bytes += take
              blocks += 1
              offset += take
              index += 1
              if progress_blocks > 0 and blocks % progress_blocks == 0 {
                eprint f"{name}: {read_bytes} bytes verified"
              }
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

## Runs integrity extents in order, stopping at the first failure.
## Kind is one of full-integrity, sampled-integrity or verify-only.
export proc run_suite(h: diskio.DiskHandle, path: Path, kind: Str, extents: List[workloads.NamedExtent], seed: Int, verify_only: Bool, align: Int, deadline_ns: Int = 0, progress_blocks: Int = 0) -> Result[IntegrityResult, Error] {
  let start_ns = time.monotonic()?
  var total_write = 0
  var total_read = 0
  var total_blocks = 0
  var total_io_errors = 0
  var total_mismatches = 0
  var first_mismatch = -1
  var failure: Str? = null
  var done_extents: List[ExtentIntegrity] = []
  for named in extents {
    if failure != null {
      continue
    }
    let result = run_extent(h, path, integrity_name(kind, named.suffix), named.extent, seed, verify_only, align, deadline_ns, progress_blocks)?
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
