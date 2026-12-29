##! Run repository checks with the pinned runtime and checker.
enum Gate { Contract, Safety, Io, Workloads, Integrity, Shred, Movies, Bench, Lint }

cli main(name: Str) {
  let gate = match name {
    "clean" => {
      let dist = p"./dist"
      guard !dist.is_symlink() and (!dist.exists() or dist.is_dir()?) else {
        fail "make clean: ./dist must be a local build directory"
      }
      run rm -rf -- ./dist
      return Ok(())
    }
    "lint" => Lint
    "movies-check" => Movies
    "bench-check" => Bench
    "disk-contract" => Contract
    "disk-safety" => Safety
    "disk-io" => Io
    "disk-workloads" => Workloads
    "disk-integrity" => Integrity
    "disk-shred" => Shred
    else => { fail "unknown repository task" }
  }
  let temp = fs.cwd()? / ".work/tmp"
  let work = temp / name
  work.mkdir(parents: true)?
  let receipt = work / "provenance.json"
  let products = run.capture --text bootstrap/xsh-products $receipt
  guard products.status.ok else { fail products.stderr }
  let lines = products.stdout.lines()
  guard lines.len() == 2 and lines[0].starts_with("XSH=") and lines[1].starts_with("XSHT=") else {
    fail "expected the pinned XSH and XSHT paths"
  }
  let xsh = lines[0][4..]
  let xsht = lines[1][5..]
  let inputs = match gate {
    Movies => [@g"xsh/movies/*.xsh", @g"xsh/movies/tests/*.xsh"]
    Bench => [@g"bench/*.xsh", @g"bench/tests/*.xsh"]
    Lint => [p"scripts/checks.xsh", @g"xsh/movies/*.xsh", @g"xsh/movies/tests/*.xsh", @g"xsh/disk/*.xsh", @g"src/tool/disk_xsh/*.xsh", @g"src/tool/movies_xsh/*.xsh", @g"src/tool/launcher_xsh/*.xsh", @g"bench/*.xsh", @g"bench/tests/*.xsh"]
    Io => [p"xsh/disk/diskio.xsh", p"xsh/disk/tests/diskio_test.xsh"]
    Workloads => [p"xsh/disk/workloads.xsh", p"xsh/disk/tests/workloads_test.xsh"]
    Integrity => [p"xsh/disk/integrity.xsh", p"xsh/disk/tests/integrity_test.xsh"]
    Shred => [p"xsh/disk/shred.xsh", p"xsh/disk/backend.xsh", p"xsh/disk/tests/shred_test.xsh"]
    Contract | Safety => [@g"xsh/disk/*.xsh", @g"xsh/disk/tests/*.xsh"]
  }
  run $xsht check @inputs
  if gate == .Lint {
    for script in [p"packaging/scripts/tool", p"bootstrap/buildlib-tasks", p"bootstrap/xsh-products"] {
      run sh -n $script
    }
    if let Ok(checker) = process.which("shellcheck") {
      run $checker packaging/scripts/tool
    }
    return Ok(())
  }
  let suite = match gate {
    Movies => p"xsh/movies"
    Bench => p"bench"
    else => p"xsh/disk"
  }
  cd (suite) {
    env ({DL_XSH: xsh, TMPDIR: temp.display()}) { run $xsht test . }
  }
  if gate == .Contract {
    env ({XSH: xsh}) { run $xsh xsh/disk/fixtures/check.xsh }
  }
  Ok(())
}
