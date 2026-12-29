##! Paired native-vs-fio differential matrix (TOOL-64). Manual scenario
##! script, not part of make test: ../run xsh/disk/matrix.xsh [image]
##! Env overrides: FIO (default "fio"), MATRIX_PAIRS (default 5),
##! MATRIX_SECONDS (default 3).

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

proc as_float(value: Any) -> Float {
  match value.require(Float) {
    Ok(f) => f,
    Err(_) => {
      match value.require(Int) {
        Ok(i) => i.float(),
        Err(_) => {
          match value.require(Str) {
            Ok(s) => s.parse_float() ?? 0.0,
            Err(_) => 0.0,
          }
        }
      }
    }
  }
}

type RateRow = {iops: Float, mib_s: Float}

proc fio_run(fio: Str, image: Path, name: Str, rw: Str, bs: Str, seconds: Int, mixed: Bool) -> RateRow {
  let out = image.parent / f"fio-{name}.json"
  var argv: List[Str] = [fio, f"--name={name}", f"--filename={image.display()}", "--ioengine=psync", "--iodepth=1", "--output-format=json", f"--output={out.display()}", "--eta=never", f"--rw={rw}", f"--bs={bs}", "--time_based=1", f"--runtime={seconds}"]
  if mixed {
    argv += ["--rwmixread=70"]
  }
  if (env.get("MATRIX_DIRECT") ?? "") == "1" {
    argv += ["--direct=1"]
  }
  match try run.capture --text @argv {
    Err(_) => RateRow(iops: 0.0, mib_s: 0.0),
    Ok(_) => {
      match out.read_text() ?? "" {
        Err(_) => RateRow(iops: 0.0, mib_s: 0.0),
        Ok(text) => {
          let doc = json.decode(text) ?? {}
          let root_map = doc.require(Map[Str, Any]) ?? {}
          var total_iops = 0.0
          var total_bytes = 0.0
          match (root_map.get("jobs") ?? null).require(List[Any]) {
            Err(_) => {}
            Ok(jobs) => {
              if !jobs.is_empty() {
                let job = jobs[0].require(Map[Str, Any]) ?? {}
                for direction in ["read", "write"] {
                  let part = (job.get(direction) ?? null).require(Map[Str, Any]) ?? {}
                  total_iops += as_float(part.get("iops") ?? null)
                  total_bytes += as_float(part.get("io_bytes") ?? null)
                }
              }
            }
          }
          RateRow(iops: total_iops, mib_s: total_bytes / seconds.float() / 1048576.0)
        }
      }
    }
  }
}

proc native_run(image: Path, workload: workloads.Workload, size: Int) -> RateRow {
  match diskio.open_raw(image, writable: true, direct: (env.get("MATRIX_DIRECT") ?? "") == "1") {
    Err(_) => RateRow(iops: 0.0, mib_s: 0.0),
    Ok(h) => {
      match workloads.execute(h, workload, size) {
        Err(_) => {
          let _ = diskio.close(h)
          RateRow(iops: 0.0, mib_s: 0.0)
        }
        Ok(result) => {
          let _ = diskio.close(h)
          let bytes_done = result.read.bytes + result.write.bytes
          RateRow(iops: result.read.iops + result.write.iops, mib_s: bytes_done.float() / (result.elapsed_ns.float() / 1000000000.0) / 1048576.0)
        }
      }
    }
  }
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
  print "| workload | native iops | fio iops | ratio | native MiB/s | fio MiB/s |"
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
    for _ in range(pairs) {
      let n = native_run(image, workload, size)
      native_iops += [n.iops]
      native_mib += [n.mib_s]
      let f = fio_run(fio, image, workload.name, rw, bs, seconds, mixed)
      fio_iops += [f.iops]
      fio_mib += [f.mib_s]
    }
    let n_med = median(native_iops)
    let f_med = median(fio_iops)
    var ratio = 0.0
    if f_med > 0.0 {
      ratio = n_med / f_med
    }
    print f"| {workload.name} | {n_med.format(precision: 1)} | {f_med.format(precision: 1)} | {ratio.format(precision: 3)} | {median(native_mib).format(precision: 2)} | {median(fio_mib).format(precision: 2)} |"
  }
}

matrix_main()
