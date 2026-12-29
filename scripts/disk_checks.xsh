##! Run the native disk fixtures with the pinned runtime and checker.
enum Gate { Contract, Safety, Io, Workloads, Integrity, Shred }

cli main(name: Str) {
  let gate = match name {
    "disk-contract" => Contract
    "disk-safety" => Safety
    "disk-io" => Io
    "disk-workloads" => Workloads
    "disk-integrity" => Integrity
    "disk-shred" => Shred
    else => { fail "unknown disk check" }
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
    Io => [p"xsh/disk/diskio.xsh", p"xsh/disk/tests/diskio_test.xsh"]
    Workloads => [p"xsh/disk/workloads.xsh", p"xsh/disk/tests/workloads_test.xsh"]
    Integrity => [p"xsh/disk/integrity.xsh", p"xsh/disk/tests/integrity_test.xsh"]
    Shred => [p"xsh/disk/shred.xsh", p"xsh/disk/backend.xsh", p"xsh/disk/tests/shred_test.xsh"]
    Contract | Safety => [@g"xsh/disk/*.xsh", @g"xsh/disk/tests/*.xsh"]
  }
  run $xsht check @inputs
  cd (p"xsh/disk") {
    env ({DL_XSH: xsh, TMPDIR: temp.display()}) { run $xsht test . }
  }
  if gate == .Contract {
    env ({XSH: xsh}) { run uv run python xsh/disk/fixtures/check.py }
  }
  Ok(())
}
