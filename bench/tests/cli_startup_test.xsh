use cli_startup

test test_completed_work_checks_exit_and_marker {
  assert cli_startup.completed_work("Focused personal command-line tools.\n", 0)
  assert !cli_startup.completed_work("Focused personal command-line tools.\n", 1)
  assert !cli_startup.completed_work("usage: tool\n", 0)
}

test test_tool_cli_cumulative_ms_reads_importtime {
  let stderr = "import time:      1234 |      56789 | tool.cli\nimport time: 1 | 2 | other\n"
  assert cli_startup.tool_cli_cumulative_ms(stderr) == 56789.0 / 1000.0
  assert cli_startup.tool_cli_cumulative_ms("nothing here\n") == null
}

test test_report_gives_median_ratio {
  let samples = [
    cli_startup.Sample(label: "baseline", wall_seconds: 0.50, cli_cumulative_ms: 450.0, completed: true),
    cli_startup.Sample(label: "candidate", wall_seconds: 0.25, cli_cumulative_ms: 40.0, completed: true),
    cli_startup.Sample(label: "baseline", wall_seconds: 0.52, cli_cumulative_ms: 460.0, completed: true),
    cli_startup.Sample(label: "candidate", wall_seconds: 0.26, cli_cumulative_ms: 41.0, completed: true),
  ]
  let text = cli_startup.report(samples)
  assert "ratio=0.50x" in text
  assert cli_startup.median([0.50, 0.52]) == 0.51
}
