use model
use report
use safety
use workloads

pure zero_stats() -> workloads.IoStats {
  workloads.IoStats(bytes: 0, bytes_per_second: 0, iops: 0.0, latency_p50_ns: null, latency_p99_ns: null, latency_p999_ns: null)
}

test test_format_duration {
  assert report.format_duration(0.0) == "0s"
  assert report.format_duration(7.4) == "7s"
  assert report.format_duration(8.0) == "8s"
  assert report.format_duration(65.0) == "1m 05s"
  assert report.format_duration(3661.0) == "1h 01m 01s"
  assert report.format_duration(2.5) == "2s"
  assert report.format_duration(3.5) == "4s"
}

test test_format_result_lines {
  let record = report.TestRecord(
    name: "seq-read-1m",
    elapsed_seconds: 8.0,
    failure: null,
    note: null,
    report: report.ReportData(
      errors: 0,
      read: workloads.IoStats(bytes: 8150000, bytes_per_second: 8100000, iops: 8.0, latency_p50_ns: 46920000, latency_p99_ns: 3003120000, latency_p999_ns: 3003120000),
      write: zero_stats(),
    ),
  )
  let lines = report.format_result(record).split("\n")
  assert lines.len() == 2
  assert lines[0] == "seq-read-1m              PASS [8s]"
  assert lines[1] == "  read  8.1 MB/s, 8 IOPS, latency p50 46.92 ms, p99 3003.12 ms, p99.9 3003.12 ms"
  let failed = report.TestRecord(name: "flush-device-cache", elapsed_seconds: 0.4, failure: "boom", note: "not supported by this device", report: null)
  assert report.format_result(failed) == "flush-device-cache       FAIL (boom) (not supported by this device) [0s]"
}

test test_counted_errors_and_empty_suites_fail_closed {
  let data = report.ReportData(errors: 1, read: zero_stats(), write: zero_stats())
  let record = report.TestRecord(name: "verify-only", elapsed_seconds: 1.0, failure: null, note: null, report: data)
  assert !report.passed_of([])
  assert !report.passed_of([record])
  assert "FAIL" in report.format_result(record)
}

test test_banner_width {
  let banner = report.banner("SUMMARY disk4")
  assert banner.byte_len() == 72
  assert "SUMMARY disk4" in banner
}

test test_write_report_merges_partials { |ctx|
  let dir = test.temp_dir(ctx, name: "report")?
  let info = sample_info()?
  let record = report.TestRecord(name: "seq-read-1m", elapsed_seconds: 1.0, failure: null, note: null, report: null)
  let partial = dir / "disk4.json"
  report.write_partial(partial, info, [record])?
  let report_path = dir / "report.json"
  report.write_final_report(report_path, "scan", "macos", [partial])?
  let raw = json.decode(report_path.read_text()?)?
  let doc = raw.require(Map[Str, Any])?
  assert doc.get("command")? == "scan"
  assert doc.get("fio_version")? == "native"
  assert doc.get("passed")? == true
  let disks = doc.get("disks")?.require(List[Any])?
  assert disks.len() == 1
  match report.check_report_path(report_path) {
    Ok(_) => {
      fail "existing report path was accepted"
    }
    Err(_) => {}
  }
}

proc sample_info() -> Result[model.DiskInfo, Error] {
  let raw = json.decode("""{"DeviceIdentifier": "disk4", "DeviceNode": "/dev/disk4", "RawDeviceNode": "/dev/rdisk4", "WholeDisk": true, "Writable": true, "WritableMedia": true, "Internal": false, "TotalSize": 1990000000, "DeviceBlockSize": 512}""")?
  model.from_json(raw)
}
