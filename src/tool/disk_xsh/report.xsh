##! Result formatting and JSON report writing with the Python schema.
##! The fio_version field reads "native": schema keys are unchanged,
##! but no fio binary participates in the measurement any more.

use model
use safety
use workloads

## One direction's fio-shaped statistics block.
export type ReportData = {errors: Int, read: workloads.IoStats, write: workloads.IoStats}

## One test outcome as printed and stored.
export type TestRecord = {
  name: Str,
  elapsed_seconds: Float,
  failure: Str?,
  note: Str?,
  report: ReportData?,
}

## One disk entry for a report.
export type ReportEntry = {info: model.DiskInfo, results: List[TestRecord]}

## Per-target partial report exchanged with the privileged worker.
export type PartialReport = {disk: model.DiskInfo, results: List[TestRecord]}

pure round_half_even(value: Float) -> Int {
  let floor = match value.floor() {
    Ok(n) => n,
    Err(_) => 0,
  }
  let frac = value - floor.float()
  var rounded = floor
  if frac > 0.5 {
    rounded = floor + 1
  } else if frac == 0.5 and floor % 2 == 1 {
    rounded = floor + 1
  }
  rounded
}

pure pad2(value: Int) -> Str {
  if value < 10 {
    f"0{value}"
  } else {
    f"{value}"
  }
}

## Formats elapsed seconds like Python format_duration.
export pure format_duration(seconds: Float) -> Str {
  let rounded = round_half_even(seconds)
  let hours = rounded / 3600
  let minutes = rounded % 3600 / 60
  let secs = rounded % 60
  if hours > 0 {
    f"{hours}h {pad2(minutes)}m {pad2(secs)}s"
  } else if minutes > 0 {
    f"{minutes}m {pad2(secs)}s"
  } else {
    f"{secs}s"
  }
}

pure format_latency(ns: Int?) -> Str {
  if ns == null {
    "n/a"
  } else {
    f"{(ns.float() / 1000000.0).format(precision: 2)} ms"
  }
}

pure pad_right(text: Str, width: Int) -> Str {
  var out = text
  var i = text.byte_len()
  while i < width {
    out += " "
    i += 1
  }
  out
}

## Formats one test result exactly like Python format_result.
export pure format_result(record: TestRecord) -> Str {
  var status = "PASS"
  let failure = record.failure
  if failure != null {
    status = f"FAIL ({failure})"
  } else if !passed(record) {
    status = "FAIL (I/O errors)"
  }
  var note = ""
  let note_text = record.note
  if note_text != null {
    note = f" ({note_text})"
  }
  var lines: List[Str] = [f"{pad_right(record.name, 24)} {status}{note} [{format_duration(record.elapsed_seconds)}]"]
  let report = record.report
  if report != null {
    if report.read.bytes > 0 {
      lines += [f"  read  {(report.read.bytes_per_second.float() / 1000000.0).format(precision: 1)} MB/s, {report.read.iops.format(precision: 0)} IOPS, latency p50 {format_latency(report.read.latency_p50_ns)}, p99 {format_latency(report.read.latency_p99_ns)}, p99.9 {format_latency(report.read.latency_p999_ns)}"]
    }
    if report.write.bytes > 0 {
      lines += [f"  write {(report.write.bytes_per_second.float() / 1000000.0).format(precision: 1)} MB/s, {report.write.iops.format(precision: 0)} IOPS, latency p50 {format_latency(report.write.latency_p50_ns)}, p99 {format_latency(report.write.latency_p99_ns)}, p99.9 {format_latency(report.write.latency_p999_ns)}"]
    }
  }
  lines.join(separator: "\n")
}

## Returns the 72-column centered section banner.
export pure banner(title: Str) -> Str {
  let label = f" {title} "
  let total = 72 - label.byte_len()
  var left = total / 2
  if total % 2 == 1 {
    left += 1
  }
  let right = 72 - label.byte_len() - left
  var out = ""
  for _ in range(left) {
    out += "="
  }
  out += label
  for _ in range(right) {
    out += "="
  }
  out
}

## Current UTC timestamp in Python isoformat seconds shape.
export proc finished_at_now() -> Result[Str, Error] {
  time.format(time.now() * 1000000, "%Y-%m-%dT%H:%M:%S+00:00", utc: true)
}

proc platform_label(kind: Str) -> Str {
  match system.uname() {
    Ok(u) => {
      if u.sysname == "Darwin" {
        match run.text sw_vers -productVersion {
          Ok(version) => f"macOS {version.trim()}",
          Err(_) => "macOS",
        }
      } else {
        f"Linux {u.release}"
      }
    }
    Err(_) => kind,
  }
}

## Refuses an existing report path or a missing parent directory.
export proc check_report_path(path: Path?) -> Result[Unit, Error] {
  if path == null {
    return Ok(())
  }
  let checked = path
  if checked.exists() ?? false {
    return Err(safety.SafetyError.Refused(f"report already exists: {checked.display()}"))
  }
  let parent = checked.parent()
  if !(parent.is_dir() ?? false) {
    return Err(safety.SafetyError.Refused(f"report directory does not exist: {parent.display()}"))
  }
  Ok(())
}

## Writes one worker partial report exclusively.
export proc write_partial(path: Path, info: model.DiskInfo, results: List[TestRecord]) -> Result[Unit, Error] {
  let document = PartialReport(disk: info, results: results)
  let text = json.encode(document)?
  let file = fs.open_file(path, writable: true, create: true, exclusive: true)?
  let _ = file.write_at(0, bytes.from_text(text))?
  file.close()
}

pure passed(record: TestRecord) -> Bool {
  let data = record.report
  record.failure == null and (data == null or data.errors == 0)
}

## A suite needs at least one result and no failures or counted errors.
export pure passed_of(results: List[TestRecord]) -> Bool {
  var ok = !results.is_empty()
  for record in results {
    if !passed(record) {
      ok = false
    }
  }
  ok
}

## Merges worker partials and writes the final report exclusively.
export proc write_final_report(path: Path, command: Str, kind: Str, partials: List[Path]) -> Result[Unit, Error] {
  var disks: List[Any] = []
  var all_passed = !partials.is_empty()
  for partial in partials {
    let text = partial.read_text()?
    let raw = json.decode(text)?
    let typed = raw.require(PartialReport)?
    if !passed_of(typed.results) {
      all_passed = false
    }
    var results_with_passed: List[Any] = []
    for result in typed.results {
      results_with_passed += [{
        name: result.name, elapsed_seconds: result.elapsed_seconds, failure: result.failure,
        note: result.note, report: result.report, passed: passed(result),
      }]
    }
    disks += [{disk: typed.disk, passed: passed_of(typed.results), results: results_with_passed}]
  }
  let document: Map[Str, Any] = {
    command: command,
    finished_at: finished_at_now()?,
    fio_version: "native",
    platform: platform_label(kind),
    passed: all_passed,
    disks: disks,
  }
  let text = json.encode(document)?
  match fs.open_file(path, writable: true, create: true, exclusive: true) {
    Err(e) => {
      return Err(safety.SafetyError.Refused(f"could not write report {path.display()}: {e.message}"))
    }
    Ok(file) => {
      match file.write_at(0, bytes.from_text(text)) {
        Err(e) => {
          let _ = file.close()
          let _ = path.remove()
          return Err(safety.SafetyError.Refused(f"could not write report {path.display()}: {e.message}"))
        }
        Ok(_) => {
          file.close()?
        }
      }
    }
  }
  print ""
  print f"Report: {path.display()}"
  Ok(())
}
