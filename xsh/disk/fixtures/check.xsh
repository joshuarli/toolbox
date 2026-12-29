##! Frozen disk contract checker: entry/parse differential cases against
##! manifest.json plus frozen help drift. Run via make disk-contract.

type EntryCase = {
  name: Str,
  kind: Str,
  fixture: Str,
  args: List[Str],
  expected_stdout: Str,
  expected_stderr: Str,
  expected_exit: Int,
}

type ParseCase = {
  name: Str,
  args: List[Str],
  expected_stdout: Str,
  expected_stderr: Str,
  expected_exit: Int,
}

type HelpCase = {files: Map[Str, Str]}

type Manifest = {
  cases: List[EntryCase],
  parse_cases: List[ParseCase],
  help_case: HelpCase,
}

pure py_repr(text: Str) -> Str {
  var out = "'"
  var i = 0
  while i < text.byte_len() {
    let ch = text[i..i + 1]
    if ch == "\\" {
      out += "\\\\"
    } else if ch == "'" {
      out += "\\'"
    } else if ch == "\n" {
      out += "\\n"
    } else if ch == "\r" {
      out += "\\r"
    } else if ch == "\t" {
      out += "\\t"
    } else {
      out += ch
    }
    i += 1
  }
  out + "'"
}

proc compare_case(name: Str, stdout: Str, stderr: Str, exit_code: Int, expected_stdout: Str, expected_stderr: Str, expected_exit: Int, failures: List[Str]) -> List[Str] {
  var problems: List[Str] = []
  if stdout != expected_stdout {
    problems += [f"stdout mismatch:\nexpected={py_repr(expected_stdout)}\nactual={py_repr(stdout)}"]
  }
  if stderr != expected_stderr {
    problems += [f"stderr mismatch:\nexpected={py_repr(expected_stderr)}\nactual={py_repr(stderr)}"]
  }
  if exit_code != expected_exit {
    problems += [f"exit mismatch: expected={expected_exit} actual={exit_code}"]
  }
  if problems.is_empty() {
    print f"PASS {name}"
    failures
  } else {
    failures + [f"{name}: {problems.join(separator: "; ")}"]
  }
}

cli main() {
  let here = process.script_path()?.parent()?
  let root = here.parent().parent().parent()
  let manifest_text = (here / "manifest.json").read_text()?
  let manifest = json.decode(manifest_text)?.require(Manifest)?
  let xsh = env.get("XSH") ?? ""
  var failures: List[Str] = []
  let entry = root / "xsh" / "disk" / "disk.xsh"
  if xsh == "" {
    failures += ["no xsh runtime: set XSH or run via make disk-contract"]
  } else {
    for case in manifest.cases {
      let fixture = here / case.fixture
      let argv: List[Str] = [xsh, entry.display(), "--", case.kind, "--fixture", fixture.display()] + case.args
      let captured = run.capture --text @argv
      let code = captured.status.exit_code() ?? -1
      failures = compare_case(case.name, captured.stdout, captured.stderr, code, case.expected_stdout, case.expected_stderr, case.expected_exit, failures)
    }
    for case in manifest.parse_cases {
      let argv: List[Str] = [xsh, entry.display(), "--"] + case.args
      let captured = run.capture --text @argv
      let code = captured.status.exit_code() ?? -1
      failures = compare_case(case.name, captured.stdout, captured.stderr, code, case.expected_stdout, case.expected_stderr, case.expected_exit, failures)
    }
  }
  let wanted: Map[Str, List[Str]] = {
    tool: ["--help"],
    disk: ["disk", "--help"],
    info: ["disk", "info", "--help"],
    scan: ["disk", "scan", "--help"],
    bench: ["disk", "bench", "--help"],
    qualify: ["disk", "qualify", "--help"],
    shred: ["disk", "shred", "--help"],
  }
  for name in manifest.help_case.files.keys() {
    let rel = manifest.help_case.files.get(name) ?? ""
    let frozen = (here / rel).read_text()?
    let tool_args = wanted.get(name) ?? []
    var proc_stdout = ""
    var proc_code = -1
    cd (root) {
      let help_argv: List[Str] = ["./tool"] + tool_args
      let captured = run.capture --text @help_argv
      proc_stdout = captured.stdout
      proc_code = captured.status.exit_code() ?? -1
    }
    if proc_stdout != frozen or proc_code != 0 {
      failures += [f"help/{name}: frozen help drift"]
    } else {
      print f"PASS help/{name}"
    }
  }
  for failure in failures {
    eprint f"FAIL {failure}"
  }
  if !failures.is_empty() {
    eprint f"{failures.len()} contract case(s) failed"
    exit 1
  }
  print "all disk contract cases passed"
}
