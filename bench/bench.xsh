##! Paired CLI startup benchmark entry. Library: cli_startup.xsh.

use cli_startup

var runs = 5
var reference: Str? = null
var i = 0
while i < args.len() {
  let token = args[i]
  if token == "--runs" {
    if i + 1 >= args.len() {
      eprint "usage: cli_startup [--runs N] [--ref REV]"
      exit 2
    }
    runs = args[i + 1].parse_int() ?? 5
    i += 2
    continue
  }
  if token.starts_with("--runs=") {
    runs = token[7..].parse_int() ?? 5
    i += 1
    continue
  }
  if token == "--ref" {
    if i + 1 >= args.len() {
      eprint "usage: cli_startup [--runs N] [--ref REV]"
      exit 2
    }
    reference = args[i + 1]
    i += 2
    continue
  }
  if token.starts_with("--ref=") {
    reference = token[6..]
    i += 1
    continue
  }
  eprint f"unknown argument: {token}"
  exit 2
}
let repo = process.script_path()?.parent().parent()
let candidate_src = repo / "src"
var baseline_src = candidate_src
var worktree: Path? = null
let reference_value = reference
if reference_value != null {
  let pid = process.current_pid()?
  let tmp = env.get("TMPDIR") ?? "/tmp"
  let dir = fp"{tmp}/tool-bench-{pid}"
  dir.mkdir(parents: true)?
  let added = run.status git -C $repo.display() worktree add --detach $dir.display() $reference_value
  if (added.exit_code() ?? 1) != 0 {
    eprint "could not create baseline worktree"
    exit 1
  }
  worktree = dir
  baseline_src = dir / "src"
}
defer {
  let cleanup_path = worktree
  if cleanup_path != null {
    let _ = run.status git -C $repo.display() worktree remove --force $cleanup_path.display()
  }
}
let python = env.get("PYTHON") ?? "python3"
var samples: List[cli_startup.Sample] = []
var count = runs
if count < 1 {
  count = 1
}
for _ in range(count) {
  if reference_value != null {
    samples += [cli_startup.measure("baseline", baseline_src, python)?]
  }
  samples += [cli_startup.measure("candidate", candidate_src, python)?]
}
print ${cli_startup.report(samples)}
var all_completed = true
for sample in samples {
  if !sample.completed {
    all_completed = false
  }
}
if !all_completed {
  eprint "incomplete work detected"
  exit 1
}
