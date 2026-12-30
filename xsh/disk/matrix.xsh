##! Paired native-vs-fio differential matrix (TOOL-64). Manual scenario
##! script, not part of make test: ../run xsh/disk/matrix.xsh [image]
##! Env overrides: FIO (default "fio"), MATRIX_PAIRS (default 5),
##! MATRIX_SECONDS (default 3), MATRIX_DIRECT=1 for direct I/O.

use diskio
use workloads

proc median(values: List[Float]) -> Float {
  var sorted: List[Float] = []
  for value in values {
    var result: List[Float] = []
    var inserted = false
    for existing in sorted {
      if !inserted and value < existing {
        result += [value]
        inserted = true
      }
      result += [existing]
    }
    if !inserted {
      result += [value]
    }
    sorted = result
  }
  if sorted.is_empty() {
    0.0
  } else if sorted.len() % 2 == 1 {
    sorted[sorted.len() / 2]
  } else {
    (sorted[sorted.len() / 2 - 1] + sorted[sorted.len() / 2]) / 2.0
  }
}

type FioDirection = {iops: Float, io_bytes: Int}
type FioJob = {error: Int, read: FioDirection, write: FioDirection}
type FioOutput = {jobs: List[FioJob]}
type RateRow = {iops: Float, mib_s: Float}

proc fio_run(fio: Str, image: Path, name: Str, rw: Str, bs: Str, seconds: Int, mixed: Bool) -> Result[RateRow, Error] {
  let out = image.parent / f"fio-{name}.json"
  var argv: List[Str] = [fio, f"--name={name}", f"--filename={image.display()}", "--ioengine=psync", "--iodepth=1", "--output-format=json", f"--output={out.display()}", "--eta=never", f"--rw={rw}", f"--bs={bs}", "--time_based=1", f"--runtime={seconds}"]
  if mixed {
    argv += ["--rwmixread=70"]
  }
  if (env.get("MATRIX_DIRECT") ?? "") == "1" {
    argv += ["--direct=1"]
  }
  run @argv
  let doc = json.decode(out.read_text()?)?.require(FioOutput)?
  if doc.jobs.len() != 1 or doc.jobs[0].error != 0 {
    fail "expected one successful fio job"
  }
  let job = doc.jobs[0]
  let total = job.read.io_bytes + job.write.io_bytes
  Ok(RateRow(iops: job.read.iops + job.write.iops, mib_s: total.float() / seconds.float() / 1048576.0))
}

proc native_run(image: Path, workload: workloads.Workload, size: Int) -> Result[RateRow, Error] {
  let h = diskio.open_raw(image, writable: true, direct: (env.get("MATRIX_DIRECT") ?? "") == "1")?
  let executed = workloads.execute(h, workload, size)
  diskio.close(h)?
  let result = executed?
  if result.failure != null or result.errors != 0 {
    fail "native workload failed"
  }
  let bytes_done = result.read.bytes + result.write.bytes
  Ok(RateRow(iops: result.read.iops + result.write.iops, mib_s: bytes_done.float() / (result.elapsed_ns.float() / 1000000000.0) / 1048576.0))
}

proc matrix_main() {
  let fio = env.get("FIO") ?? "fio"
  let pairs = (env.get("MATRIX_PAIRS") ?? "5").parse_int() ?? 5
  let seconds = (env.get("MATRIX_SECONDS") ?? "3").parse_int() ?? 3
  var image = p".work/tmp/fio-matrix.img"
  if args.len() > 0 {
    image = Path(args[0])
  }
  let size = 512 * 1024 * 1024
  if !(image.is_file() ?? false) {
    image.parent.mkdir(parents: true)?
    image.write(bytes.zero(size)?)?
  }
  let benchmarks = workloads.read_benchmarks(seconds) + workloads.write_benchmarks(seconds)
  print "# fio differential matrix (paired interleaved, median)"
  print f"# fio={fio} pairs={pairs} seconds={seconds} direct={(env.get("MATRIX_DIRECT") ?? "0")}"
  print "| workload | native iops | fio iops | median paired ratio | native MiB/s | fio MiB/s |"
  print "|---|---|---|---|---|---|"
  for workload in benchmarks {
    var rw = "read"
    var bs = "1m"
    var mixed = false
    if workload.name == "seq-read-1m" {
      rw = "read"
      bs = "1m"
    } else if workload.name == "rand-read-4k" {
      rw = "randread"
      bs = "4k"
    } else if workload.name == "seq-write-1m" {
      rw = "write"
      bs = "1m"
    } else if workload.name == "rand-write-4k" {
      rw = "randwrite"
      bs = "4k"
    } else if workload.name == "rand-70r30w-4k" {
      rw = "randrw"
      bs = "4k"
      mixed = true
    }
    var native_iops: List[Float] = []
    var fio_iops: List[Float] = []
    var native_mib: List[Float] = []
    var fio_mib: List[Float] = []
    var ratios: List[Float] = []
    for pair in range(pairs) {
      let n = native_run(image, workload, size)?
      native_iops += [n.iops]
      native_mib += [n.mib_s]
      let f = fio_run(fio, image, workload.name, rw, bs, seconds, mixed)?
      if n.iops <= 0.0 or f.iops <= 0.0 or n.mib_s <= 0.0 or f.mib_s <= 0.0 {
        fail f"empty sample for {workload.name}, pair {pair}"
      }
      ratios += [n.iops / f.iops]
      eprint f"{workload.name} {pair} {n.iops} {f.iops}"
      fio_iops += [f.iops]
      fio_mib += [f.mib_s]
    }
    let n_med = median(native_iops)
    let f_med = median(fio_iops)
    let ratio = median(ratios)
    print f"| {workload.name} | {n_med.format(precision: 1)} | {f_med.format(precision: 1)} | {ratio.format(precision: 3)} | {median(native_mib).format(precision: 2)} | {median(fio_mib).format(precision: 2)} |"
  }
}

matrix_main()
