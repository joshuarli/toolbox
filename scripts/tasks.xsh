use task_runner

let root = process.script_path()?.resolve()?.parent().parent()

let catalog = task_runner.Catalog(
  steps: [
    task_runner.Step(name: "disk-contract", needs: [], resources: ["disk-checks"], effects: [.Write], action: .Argv(["make", "disk-contract"])),
    task_runner.Step(name: "disk-io", needs: [], resources: ["disk-checks"], effects: [.Write], action: .Argv(["make", "disk-io"])),
    task_runner.Step(name: "disk-safety", needs: [], resources: ["disk-checks"], effects: [.Write], action: .Argv(["make", "disk-safety"])),
    task_runner.Step(name: "disk-workloads", needs: [], resources: ["disk-checks"], effects: [.Write], action: .Argv(["make", "disk-workloads"])),
    task_runner.Step(name: "disk-integrity", needs: [], resources: ["disk-checks"], effects: [.Write], action: .Argv(["make", "disk-integrity"])),
    task_runner.Step(name: "disk-shred", needs: [], resources: ["disk-checks"], effects: [.Write], action: .Argv(["make", "disk-shred"])),
    task_runner.Step(name: "bench-check", needs: [], resources: ["disk-checks"], effects: [.Write], action: .Argv(["make", "bench-check"])),
    task_runner.Step(name: "movies-check", needs: [], resources: ["disk-checks"], effects: [.Write], action: .Argv(["make", "movies-check"])),
    task_runner.Step(name: "disk-python", needs: [], resources: ["disk-checks"], effects: [.Write], action: .Argv(["uv", "run", "pytest", "-p", "no:parallel", "tests/test_disk.py", "tests/test_disk_linux.py", "tests/test_disk_shred.py", "tests/test_disk_ata.py", "tests/test_macos.py", "tests/test_preflight.py", "tests/test_cli.py"])),
  ],
  tasks: [
    task_runner.Task(name: "disk-contract", summary: "freeze and reproduce the Python disk contract in XSH", targets: ["disk-contract", "disk-python"]),
    task_runner.Task(name: "disk-io", summary: "qualify positioned and direct I/O primitives", targets: ["disk-io"]),
    task_runner.Task(name: "disk-safety", summary: "port disk inventory and attachment-bound safety", targets: ["disk-safety"]),
    task_runner.Task(name: "disk-workloads", summary: "implement the typed fio-subset workload engine", targets: ["disk-workloads"]),
    task_runner.Task(name: "disk-integrity", summary: "port full and sampled qualification with persistent verification", targets: ["disk-integrity"]),
    task_runner.Task(name: "disk-shred", summary: "port shred and ATA erase with recovery", targets: ["disk-shred"]),
    task_runner.Task(name: "bench-check", summary: "port CLI startup benchmark to XSH", targets: ["bench-check"]),
    task_runner.Task(name: "movies-check", summary: "port movies ffprobe parsing to XSH", targets: ["movies-check"]),
  ],
)

let temp = root / ".work/tmp"
temp.mkdir(parents: true)?
let interrupted = fs.temp_sibling(temp / "buildlib-tasks")?
defer task_runner.reraise(interrupted)

on SIGHUP [fs, process, error] {
  interrupted.write("HUP")
  exit 129
}
on SIGINT [fs, process, error] {
  interrupted.write("INT")
  exit 130
}
on SIGQUIT [fs, process, error] {
  interrupted.write("QUIT")
  exit 131
}
on SIGTERM [fs, process, error] {
  interrupted.write("TERM")
  exit 143
}

proc apply(name: Str) {
  task_runner.execute(catalog, root, name)
}

exit task_runner.run_cli(catalog, root, args, apply)?
