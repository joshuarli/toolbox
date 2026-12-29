##! Paired CLI startup benchmark: interleaved baseline/candidate wall
##! time, checking the help output completed. With --ref REF, the
##! baseline runs from a detached worktree at that revision.

## One timed startup sample.
export type Sample = {
  label: Str,
  wall_seconds: Float,
  cli_cumulative_ms: Float?,
  completed: Bool,
}

## True when the run exited 0 and printed the program description.
export pure completed_work(stdout: Str, exit_code: Int) -> Bool {
  exit_code == 0 and "Focused personal command-line tools." in stdout
}

## Extracts tool.cli cumulative import time (ms) from -X importtime output.
export pure tool_cli_cumulative_ms(stderr: Str) -> Float? {
  for line in stderr.split("\n") {
    let parts = line.split("|")
    if parts.len() >= 3 and parts[parts.len() - 1].trim() == "tool.cli" {
      let cumulative = parts[1].trim().parse_float() ?? 0.0
      return cumulative / 1000.0
    }
  }
  null
}

## Median of a non-empty list.
export pure median(values: List[Float]) -> Float {
  if values.is_empty() {
    return 0.0
  }
  let sorted = values |> sort()
  let mid = sorted.len() / 2
  if sorted.len() % 2 == 1 {
    sorted[mid]
  } else {
    (sorted[mid - 1] + sorted[mid]) / 2.0
  }
}

## Formats the sample table plus median wall summary.
export pure report(samples: List[Sample]) -> Str {
  var lines: List[Str] = ["label  wall_s  cli_cumulative_ms  completed"]
  var baselines: List[Float] = []
  var candidates: List[Float] = []
  for sample in samples {
    var cli = "-"
    let cumulative = sample.cli_cumulative_ms
    if cumulative != null {
      cli = cumulative.format(precision: 1)
    }
    lines += [f"{sample.label}  {sample.wall_seconds.format(precision: 3)}  {cli}  {sample.completed}"]
    if sample.label == "baseline" {
      baselines += [sample.wall_seconds]
    }
    if sample.label == "candidate" {
      candidates += [sample.wall_seconds]
    }
  }
  if !baselines.is_empty() and !candidates.is_empty() {
    let base = median(baselines)
    let cand = median(candidates)
    lines += [f"median wall: baseline={base.format(precision: 3)}s candidate={cand.format(precision: 3)}s ratio={(cand / base).format(precision: 2)}x"]
  } else if !candidates.is_empty() {
    lines += [f"median wall: candidate={median(candidates).format(precision: 3)}s"]
  }
  lines.join(separator: "\n")
}

## Samples one startup with the restricted interpreter environment.
export proc measure(label: Str, src: Path, python: Str) -> Result[Sample, Error] {
  let start = time.monotonic()?
  var captured_stdout = ""
  var captured_stderr = ""
  var captured_code = -1
  env ({PYTHONPATH: src.display(), PATH: "/usr/bin:/bin:/usr/sbin:/sbin"}) {
    let captured = run.capture --text $python -X importtime -m tool --help
    captured_stdout = captured.stdout
    captured_stderr = captured.stderr
    captured_code = captured.status.exit_code() ?? -1
  }
  let finish = time.monotonic()?
  Ok(Sample(
    label: label,
    wall_seconds: (finish - start).float() / 1000000000.0,
    cli_cumulative_ms: tool_cli_cumulative_ms(captured_stderr),
    completed: completed_work(captured_stdout, captured_code),
  ))
}
