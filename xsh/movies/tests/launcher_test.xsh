type LaunchResult = {code: Int, out: Str, err: Str}

proc run_launcher(args: List[Str], tool_xsh: Str) -> LaunchResult {
  let argv = ["env", f"TOOL_XSH={tool_xsh}", "sh", "../../tool"] + args
  match try run.capture --text @argv {
    Ok(captured) => LaunchResult(code: captured.status.exit_code() ?? 1, out: captured.stdout, err: captured.stderr),
    Err(_) => LaunchResult(code: 99, out: "", err: ""),
  }
}

test test_launcher_top_help_frozen {
  let result = run_launcher([], "/nonexistent-tool-xsh-probe")
  assert result.code == 0
  assert "{disk,movies}" in result.out
}

test test_launcher_invalid_choice_exit2 {
  let result = run_launcher(["bogus"], "/nonexistent-tool-xsh-probe")
  assert result.code == 2
  assert "invalid choice: 'bogus'" in result.err
}

test test_launcher_movies_requires_subcommand {
  let result = run_launcher(["movies"], "/nonexistent-tool-xsh-probe")
  assert result.code == 2
  assert "the following arguments are required: movies_cmd" in result.err
}

test test_launcher_movies_help_frozen {
  let result = run_launcher(["movies", "--help"], "/nonexistent-tool-xsh-probe")
  assert result.code == 0
  assert "{prepare,optimize,convert,inspect,compare,encode,generate-library}" in result.out
}

test test_launcher_disk_subhelp_frozen {
  let result = run_launcher(["disk", "info", "--help"], "/nonexistent-tool-xsh-probe")
  assert result.code == 0
  assert "Show identity" in result.out
}

test test_launcher_encode_help_matches_fixture {
  let result = run_launcher(["movies", "encode", "--help"], "/nonexistent-tool-xsh-probe")
  assert result.code == 0
  let fixture = (p"fixtures/help/encode.txt").read_bytes() ?? bytes.from_text("")
  assert result.out == fixture.decode_lossy()
}

test test_launcher_scan_dispatch {
  let runtime = env.get("DL_XSH") ?? ""
  if runtime == "" {
    return
  }
  let result = run_launcher(["movies", "scan", "fixtures/generated"], runtime)
  assert result.code == 0
  assert "files scanned" in result.out or "No video files" in result.out
}
