##! Typed fio-subset workload engine: synchronous depth-one positioned
##! I/O with time-based ramps, seeded random offsets, separate read and
##! write counters and latency percentiles. Algorithms that generalize
##! belong to this module; disk policy stays with callers.

use diskio

## I/O pattern names mirror the frozen fio argv directions.
export enum Direction: Str { Read = "read", Write = "write", RandRead = "randread", RandWrite = "randwrite", RandMixed = "randrw" }

## One aligned byte range of a device or file.
export type Extent = {offset: Int, size: Int, block_size: Int}

## An extent plus its workload-name suffix.
export type NamedExtent = {suffix: Str, extent: Extent}

## One workload to execute. Seconds zero means finite extent-bound;
## seed zero derives a fresh seed per run.
export type Workload = {
  name: Str,
  direction: Direction,
  block_size: Int,
  seconds: Int,
  extent: Extent?,
  mixed_read_pct: Int,
  seed: Int,
  continue_on_error: Bool,
}

## Completed-transfer statistics for one direction.
export type IoStats = {
  bytes: Int,
  bytes_per_second: Int,
  iops: Float,
  latency_p50_ns: Int?,
  latency_p99_ns: Int?,
  latency_p999_ns: Int?,
}

## Outcome of one workload execution.
export type WorkloadResult = {
  name: Str,
  elapsed_ns: Int,
  failure: Str?,
  errors: Int,
  read: IoStats,
  write: IoStats,
}

## Errors detected by this module before any host transfer.
export error WorkloadError = Invalid(message: Str)

const KIB = 1024
const MIB = 1024 * KIB
const NS_PER_SEC = 1000000000

pure workload(name: Str, direction: Direction, block_size: Int, seconds: Int, extent: Extent?, seed: Int) -> Workload {
  var mixed = 100
  var cont = false
  match direction {
    Read => {
      cont = true
    }
    RandRead => {
      cont = true
    }
    RandMixed => {
      mixed = 70
    }
    else => {}
  }
  Workload(
    name: name,
    direction: direction,
    block_size: block_size,
    seconds: seconds,
    extent: extent,
    mixed_read_pct: mixed,
    seed: seed,
    continue_on_error: cont,
  )
}

## Read-only performance workloads: 1 MiB sequential, 4 KiB random.
export pure read_benchmarks(seconds: Int) -> List[Workload] {
  [
    workload("seq-read-1m", Read, MIB, seconds, null, 0),
    workload("rand-read-4k", RandRead, 4 * KIB, seconds, null, 0),
  ]
}

## Write performance workloads: sequential, random and 70/30 mixed.
export pure write_benchmarks(seconds: Int) -> List[Workload] {
  [
    workload("seq-write-1m", Write, MIB, seconds, null, 0),
    workload("rand-write-4k", RandWrite, 4 * KIB, seconds, null, 0),
    workload("rand-70r30w-4k", RandMixed, 4 * KIB, seconds, null, 0),
  ]
}

## Covers the whole device; a trailing partial MiB gets its own extent.
export pure full_capacity_extents(total_size: Int, block_size: Int) -> List[NamedExtent] {
  let aligned = total_size - total_size % MIB
  var out: List[NamedExtent] = []
  if aligned > 0 {
    out += [NamedExtent(suffix: "", extent: Extent(offset: 0, size: aligned, block_size: MIB))]
  }
  if aligned != total_size {
    out += [NamedExtent(suffix: "-tail", extent: Extent(offset: aligned, size: total_size - aligned, block_size: block_size))]
  }
  out
}

## Covers about two percent of the device in twenty spread regions.
export pure sampled_extents(total_size: Int, block_size: Int) -> List[NamedExtent] {
  if total_size <= 512 * MIB {
    return full_capacity_extents(total_size, block_size)
  }
  let regions = 20
  var budget = total_size / 50
  let cap = 8 * 1024 * MIB
  if budget > cap {
    budget = cap
  }
  var region_size = budget / regions
  region_size -= region_size % MIB
  if region_size <= 0 {
    return full_capacity_extents(total_size, block_size)
  }
  let stride = total_size / regions
  var out: List[NamedExtent] = []
  for index in range(regions) {
    var start = index * stride
    start -= start % MIB
    var size = region_size
    if index == regions - 1 {
      start = total_size - region_size
      start -= start % MIB
      size = total_size - start
    }
    if start + size <= total_size {
      out += [NamedExtent(suffix: f"-sample{index + 1}", extent: Extent(offset: start, size: size, block_size: MIB))]
    }
  }
  if out.is_empty() {
    full_capacity_extents(total_size, block_size)
  } else {
    out
  }
}

## Sequential full-device read workloads, tail included.
export pure scan_workloads(total_size: Int, block_size: Int) -> List[Workload] {
  var out: List[Workload] = []
  for named in full_capacity_extents(total_size, block_size) {
    out += [workload(f"full-read{named.suffix}", Read, named.extent.block_size, 0, named.extent, 0)]
  }
  out
}

## Maps any seed into the Park-Miller state range.
export pure normalize_seed(seed: Int) -> Int {
  var s = seed % 2147483646
  if s <= 0 {
    s += 2147483646
  }
  s
}

## Advances the Park-Miller generator. State stays below 2^31-1, so the
## multiply never overflows a signed 64-bit integer.
export pure next_rand(state: Int) -> Int {
  (state * 48271) % 2147483647
}

## One random draw: a block index plus the advanced generator state.
export type RandomDraw = {index: Int, state: Int}

## Returns the next random block index and the raw generator value.
export pure random_index(state: Int, blocks: Int) -> RandomDraw {
  let next = next_rand(state)
  RandomDraw(index: next % blocks, state: next)
}

## Nearest-rank percentile of sorted samples, or null when empty.
## Pct is in thousandths: 500 is p50, 999 is p99.9.
export pure percentile(sorted_samples: List[Int], pct_thousandths: Int) -> Int? {
  let n = sorted_samples.len()
  if n == 0 {
    return null
  }
  var rank = (pct_thousandths * n + 999) / 1000
  if rank < 1 {
    rank = 1
  }
  if rank > n {
    rank = n
  }
  sorted_samples[rank - 1]
}

pure floor_int(value: Float) -> Int {
  match value.floor() {
    Ok(n) => n,
    Err(_) => 0,
  }
}

## Summarizes completed transfers into rate and latency statistics.
export pure summarize(bytes_done: Int, ops: Int, elapsed_ns: Int, samples: List[Int]) -> IoStats {
  var bps = 0
  var iops = 0.0
  if elapsed_ns > 0 {
    bps = floor_int(bytes_done.float() * 1000000000.0 / elapsed_ns.float())
    iops = ops.float() * 1000000000.0 / elapsed_ns.float()
  }
  let sorted = samples |> sort()
  IoStats(
    bytes: bytes_done,
    bytes_per_second: bps,
    iops: iops,
    latency_p50_ns: percentile(sorted, 500),
    latency_p99_ns: percentile(sorted, 990),
    latency_p999_ns: percentile(sorted, 999),
  )
}

pure is_sequential(direction: Direction) -> Bool {
  match direction {
    Read => true,
    Write => true,
    else => false,
  }
}

pure is_random(direction: Direction) -> Bool {
  match direction {
    RandRead => true,
    RandWrite => true,
    RandMixed => true,
    else => false,
  }
}

pure write_pattern(block_size: Int) -> Result[Bytes, Error] {
  var values: List[Int] = []
  for i in range(block_size) {
    values += [(i * 31 + 17) % 256]
  }
  bytes.from_ints(values)
}

## Executes one workload on an open handle. Region is the workload
## extent, or the whole handle when extent is null (timed workloads).
## Ramp time runs unmeasured before the measurement window. A nonzero
## deadline cancels between transfers and reports failure "cancelled".
export proc execute(h: diskio.DiskHandle, w: Workload, handle_size: Int, deadline_ns: Int = 0, progress_every: Int = 0) -> Result[WorkloadResult, Error] {
  if w.block_size <= 0 {
    return Err(WorkloadError.Invalid(f"invalid block size for {w.name}"))
  }
  var region_offset = 0
  var region_size = handle_size
  let extent_opt = w.extent
  if extent_opt != null {
    region_offset = extent_opt.offset
    region_size = extent_opt.size
  }
  let timed = w.seconds > 0
  if timed and w.extent == null {
    region_size -= region_size % w.block_size
  }
  if region_size <= 0 or region_size % w.block_size != 0 {
    return Err(WorkloadError.Invalid(f"invalid region size for {w.name}"))
  }
  if !timed and w.extent == null {
    return Err(WorkloadError.Invalid(f"finite workload {w.name} needs an extent"))
  }
  var raw_fd = -1
  var fd_pos = -1
  var regular: FsFile? = null
  match h {
    diskio.File(f) => {
      regular = f
    }
    diskio.Fd(n) => {
      raw_fd = n
    }
  }
  let pattern = write_pattern(w.block_size)?
  var state = w.seed
  if state == 0 {
    state = time.monotonic()?
  }
  state = normalize_seed(state)
  let start_ns = time.monotonic()?
  var ramp_seconds = 0
  if timed {
    ramp_seconds = w.seconds / 10
    if ramp_seconds > 3 {
      ramp_seconds = 3
    }
  }
  let measure_start = start_ns + ramp_seconds * NS_PER_SEC
  var end_ns = 0
  if timed {
    end_ns = measure_start + w.seconds * NS_PER_SEC
  }
  let blocks = region_size / w.block_size
  let sequential_flag = is_sequential(w.direction)
  let random_flag = is_random(w.direction)
  var cursor = region_offset
  var ops_done = 0
  var read_bytes = 0
  var write_bytes = 0
  var read_ops = 0
  var write_ops = 0
  var errors = 0
  var cancelled = false
  var read_samples: List[Int] = []
  var write_samples: List[Int] = []
  var running = true
  var now = start_ns
  while running {
    if timed and now >= end_ns {
      running = false
    }
    if deadline_ns != 0 and now >= deadline_ns {
      cancelled = true
      running = false
    }
    if running and !timed and random_flag and ops_done >= blocks {
      running = false
    }
    if running {
      var is_read = true
      var offset = cursor
      match w.direction {
        Read => {}
        Write => {
          is_read = false
        }
        RandRead => {
          state = (state * 48271) % 2147483647
          offset = region_offset + (state % blocks) * w.block_size
        }
        RandWrite => {
          is_read = false
          state = (state * 48271) % 2147483647
          offset = region_offset + (state % blocks) * w.block_size
        }
        RandMixed => {
          state = (state * 48271) % 2147483647
          offset = region_offset + (state % blocks) * w.block_size
          let pick_state = (state * 48271) % 2147483647
          is_read = pick_state % 100 < w.mixed_read_pct
          state = pick_state
        }
      }
      if sequential_flag {
        if cursor + w.block_size > region_offset + region_size {
          if timed {
            cursor = region_offset
            offset = cursor
          } else {
            running = false
          }
        }
      }
      if running {
        let measuring = now >= measure_start
        let t0 = time.monotonic()?
        var transferred = 0
        var failed = false
        if raw_fd >= 0 {
          var seek_failed = false
          if offset != fd_pos {
            match unix.seek_fd(raw_fd, offset) {
              Err(_) => {
                seek_failed = true
              }
              Ok(_) => {}
            }
          }
          if seek_failed {
            failed = true
          } else {
              if is_read {
                match unix.read_fd(raw_fd, w.block_size) {
                  Ok(data) => {
                    transferred = data.len()
                  }
                  Err(_) => {
                    failed = true
                  }
                }
              } else {
                var pos = 0
                while pos < pattern.len() and !failed {
                  match unix.write_fd(raw_fd, pattern[pos..]) {
                    Ok(n) => {
                      if n <= 0 {
                        failed = true
                      } else {
                        pos += n
                      }
                    }
                    Err(_) => {
                      failed = true
                    }
                  }
                }
                transferred = pos
                if pos < pattern.len() {
                  failed = true
                }
              }
          }
          if !failed {
            fd_pos = offset + transferred
          }
        } else if is_read {
          match diskio.read_at(h, offset, w.block_size, alignment: w.block_size, deadline_ns: deadline_ns) {
            Ok(data) => {
              transferred = data.len()
            }
            Err(_) => {
              failed = true
            }
          }
        } else {
          match diskio.write_at(h, offset, pattern, alignment: w.block_size, deadline_ns: deadline_ns) {
            Ok(n) => {
              transferred = n
            }
            Err(_) => {
              failed = true
            }
          }
        }
        let t1 = time.monotonic()?
        now = t1
        if failed {
          errors += 1
        } else {
          ops_done += 1
          if measuring {
            if is_read {
              read_bytes += transferred
              read_ops += 1
              read_samples += [t1 - t0]
            } else {
              write_bytes += transferred
              write_ops += 1
              write_samples += [t1 - t0]
            }
          }
          if progress_every > 0 and ops_done % progress_every == 0 {
            eprint f"{w.name}: {ops_done} ops, {read_bytes + write_bytes} bytes measured"
          }
        }
        if sequential_flag {
          cursor += w.block_size
        }
        if failed and !w.continue_on_error {
          running = false
        }
      }
    }
  }
  let finish_ns = time.monotonic()?
  var elapsed = finish_ns - start_ns
  if timed {
    elapsed = finish_ns - measure_start
    if elapsed < 0 {
      elapsed = 0
    }
  }
  var failure: Str? = null
  if cancelled {
    failure = "cancelled"
  } else if errors > 0 {
    failure = f"{errors} I/O or verification error(s)"
  }
  Ok(WorkloadResult(
    name: w.name,
    elapsed_ns: elapsed,
    failure: failure,
    errors: errors,
    read: summarize(read_bytes, read_ops, elapsed, read_samples),
    write: summarize(write_bytes, write_ops, elapsed, write_samples),
  ))
}
