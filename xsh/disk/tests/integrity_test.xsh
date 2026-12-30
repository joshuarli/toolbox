use diskio
use integrity
use workloads

proc test_nonce() -> Result[Bytes, Error] {
  var values: List[Int] = []
  for i in range(32) {
    values += [i + 1]
  }
  bytes.from_ints(values)
}

proc other_nonce() -> Result[Bytes, Error] {
  var values: List[Int] = []
  for i in range(32) {
    values += [200 - i]
  }
  bytes.from_ints(values)
}

test test_keystream_is_offset_and_nonce_bound {
  let nonce = test_nonce()?
  let a = integrity.keystream(nonce, 0, 512)?
  let b = integrity.keystream(nonce, 512, 512)?
  let c = integrity.keystream(other_nonce()?, 0, 512)?
  let a2 = integrity.keystream(nonce, 0, 512)?
  assert a == a2
  assert a != b
  assert a != c
}

test test_header_roundtrip_and_corruption {
  let extent = workloads.Extent(offset: 1048576, size: 2097152, block_size: 1048576)
  let block = integrity.build_header_block(test_nonce()?, extent, 512)?
  match integrity.parse_header(block, extent) {
    Ok(info) => {
      assert info.nonce == test_nonce()?
      assert info.block_count == 2
    }
    Err(e) => {
      fail f"header parse failed: {e.message}"
    }
  }
  var corrupted: List[Int] = []
  for i in range(block.len()) {
    var v = block.byte_at(i) ?? 0
    if i == 20 {
      v = (v + 1) % 256
    }
    corrupted += [v]
  }
  match integrity.parse_header(bytes.from_ints(corrupted)?, extent) {
    Ok(_) => {
      fail "corrupted header accepted"
    }
    Err(e) => {
      assert "corrupted" in e.message
    }
  }
  match integrity.parse_header(bytes.zero(512)?, extent) {
    Ok(_) => {
      fail "zero header accepted"
    }
    Err(e) => {
      assert "unrecognized" in e.message
    }
  }
}

test test_sampled_last_region_reaches_end {
  let total = 2148007936
  let sampled = workloads.sampled_extents(total, 512)
  assert sampled.len() == 20
  assert sampled[sampled.len() - 1].suffix == "-sample20"
  let last = sampled[sampled.len() - 1].extent
  assert last.offset + last.size == total
}

proc tamper(path: Path, offset: Int) -> Result[Unit, Error] {
  let h = diskio.open_regular(path, writable: true, create: false)?
  let data = diskio.read_at(h, offset, 512)?
  var bytes_out: List[Int] = []
  for i in range(data.len()) {
    var v = data.byte_at(i) ?? 0
    if i == 0 {
      v = (v + 1) % 256
    }
    bytes_out += [v]
  }
  let flipped = bytes.from_ints(bytes_out)?
  let _ = diskio.write_at(h, offset, flipped)?
  diskio.close(h)
}

proc copy_block(path: Path, from_offset: Int, to_offset: Int, length: Int) -> Result[Unit, Error] {
  let h = diskio.open_regular(path, writable: true, create: false)?
  let data = diskio.read_at(h, from_offset, length)?
  let _ = diskio.write_at(h, to_offset, data)?
  diskio.close(h)
}

proc zero_region(path: Path, offset: Int, length: Int) -> Result[Unit, Error] {
  let h = diskio.open_regular(path, writable: true, create: false)?
  let zeros = bytes.zero(length)?
  let _ = diskio.write_at(h, offset, zeros)?
  diskio.close(h)
}

test test_full_integrity_write_verify { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-full")?
  let path = dir / "data.bin"
  let total = 1048576 + 512
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let result = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512)?
  assert result.failure == null
  assert result.mismatches == 0
  assert result.io_errors == 0
  assert result.write_bytes == total
  assert result.read_bytes == total
  assert result.extents.len() == 2
  assert result.extents[0].name == "full-integrity"
  assert result.extents[1].name == "full-integrity-tail"
  diskio.close(h)?
}

test test_verify_only_recovers_identity_from_media { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-recover")?
  let path = dir / "data.bin"
  let total = 2097664
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let written = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512)?
  assert written.failure == null
  diskio.close(h)?
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, path, "verify-only", extents, bytes.zero(0)?, true, 512)?
  assert checked.failure == null
  assert checked.write_bytes == 0
  assert checked.mismatches == 0
  assert checked.read_bytes == total
  diskio.close(ro)?
}

test test_verify_only_detects_data_corruption { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-corrupt")?
  let path = dir / "data.bin"
  let total = 2097664
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let written = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512)?
  assert written.failure == null
  diskio.close(h)?
  tamper(path, 512)?
  tamper(path, 1049088)?
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, path, "verify-only", extents, bytes.zero(0)?, true, 512)?
  assert checked.failure != null
  assert checked.mismatches == 2
  assert checked.first_mismatch_offset == 512
  diskio.close(ro)?
}

test test_verify_only_detects_header_corruption { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-hdr-corrupt")?
  let path = dir / "data.bin"
  let total = 2097152
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let written = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512)?
  assert written.failure == null
  diskio.close(h)?
  tamper(path, 0)?
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, path, "verify-only", extents, bytes.zero(0)?, true, 512)?
  assert checked.failure != null
  assert "header" in (checked.failure ?? "")
  diskio.close(ro)?
}

test test_stale_block_from_previous_run_detected { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-stale")?
  let path = dir / "data.bin"
  let total = 2097152
  let extents = workloads.full_capacity_extents(total, 512)
  let h = diskio.open_regular(path, writable: true, create: true)?
  let first = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512)?
  assert first.failure == null
  let saved = diskio.read_at(h, 512, 4096)?
  let second = integrity.run_suite(h, path, "full-integrity", extents, other_nonce()?, false, 512)?
  assert second.failure == null
  let _ = diskio.write_at(h, 512, saved)?
  diskio.close(h)?
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, path, "verify-only", extents, bytes.zero(0)?, true, 512)?
  assert checked.mismatches >= 1
  assert checked.first_mismatch_offset == 512
  diskio.close(ro)?
}

test test_aliased_block_detected { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-alias")?
  let path = dir / "data.bin"
  let total = 4194304
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let written = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512)?
  assert written.failure == null
  diskio.close(h)?
  copy_block(path, 512, 1049088, 4096)?
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, path, "verify-only", extents, bytes.zero(0)?, true, 512)?
  assert checked.mismatches >= 1
  assert checked.first_mismatch_offset == 1049088
  diskio.close(ro)?
}

test test_ignored_writes_counterfeit_capacity_detected { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-counterfeit")?
  let path = dir / "data.bin"
  let total = 4194304
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let written = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512)?
  assert written.failure == null
  diskio.close(h)?
  zero_region(path, 2097152, 2097152)?
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, path, "verify-only", extents, bytes.zero(0)?, true, 512)?
  assert checked.mismatches >= 1
  assert checked.first_mismatch_offset >= 1049088
  diskio.close(ro)?
}

test test_truncated_media_detected { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-truncated")?
  let path = dir / "data.bin"
  let total = 4194304
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let written = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512)?
  assert written.failure == null
  let head = diskio.read_at(h, 0, 2097664)?
  diskio.close(h)?
  let short_path = dir / "short.bin"
  short_path.write(head)?
  let ro = diskio.open_regular(short_path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, short_path, "verify-only", extents, bytes.zero(0)?, true, 512)?
  assert checked.failure != null or checked.io_errors > 0 or checked.mismatches > 0
  diskio.close(ro)?
}

test test_mixed_run_identities_detected { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-mixed")?
  let path = dir / "data.bin"
  let total = 1048576 + 512
  let extents = workloads.full_capacity_extents(total, 512)
  let h = diskio.open_regular(path, writable: true, create: true)?
  let written = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512)?
  assert written.failure == null
  let tail_only = [extents[1]]
  let rewritten = integrity.run_suite(h, path, "full-integrity", tail_only, other_nonce()?, false, 512)?
  assert rewritten.failure == null
  diskio.close(h)?
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, path, "verify-only", extents, bytes.zero(0)?, true, 512)?
  assert checked.failure != null
  assert "mixed" in (checked.failure ?? "")
  diskio.close(ro)?
}

test test_unknown_format_detected { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-unknown")?
  let path = dir / "data.bin"
  path.write(bytes.zero(2097152)?)?
  let extents = workloads.full_capacity_extents(2097152, 512)
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, path, "verify-only", extents, bytes.zero(0)?, true, 512)?
  assert checked.failure != null
  assert "unrecognized" in (checked.failure ?? "")
  diskio.close(ro)?
}

test test_sampled_integrity_on_sparse_file { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-sampled")?
  let path = dir / "data.bin"
  let total = 2148007936
  let sampled = workloads.sampled_extents(total, 512)
  let h = diskio.open_regular(path, writable: true, create: true)?
  let result = integrity.run_suite(h, path, "sampled-integrity", sampled, test_nonce()?, false, 512)?
  assert result.failure == null
  assert result.mismatches == 0
  var expected = 0
  for named in sampled {
    expected += named.extent.size
  }
  assert result.read_bytes == expected
  assert result.extents.len() == sampled.len()
  assert result.extents[0].name == "sampled-integrity-sample1"
  diskio.close(h)?
}

test test_integrity_cancellation { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-cancel")?
  let path = dir / "data.bin"
  let total = 8388608
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let result = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, 512, deadline_ns: -1)?
  assert result.failure == "cancelled"
  assert result.read_bytes == 0
  diskio.close(h)?
}

test test_flush_failure_surfaces { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-flush")?
  let h = diskio.open_raw(dir, writable: false, direct: false)?
  match diskio.flush(h, dir) {
    diskio.Unsupported(_) => {}
    diskio.Confirmed => {
      fail "device-cache flush on a directory must not confirm"
    }
    diskio.Failed(message) => {
      fail f"directory flush refusal must classify unsupported, not failed: {message}"
    }
  }
  diskio.close(h)?
  let path = dir / "data.bin"
  path.write(bytes.zero(4096)?)?
  let fh = diskio.open_raw(path, writable: true, direct: false)?
  assert diskio.flush(fh, path) is diskio.Confirmed
  diskio.close(fh)?
}

type Verdict = {passed: Bool, failure: Str?}
type DiskVerdict = {passed: Bool, results: List[Verdict]}
type Document = {passed: Bool, disks: List[DiskVerdict]}

proc verify_cli(dir: Path, label: Str, expected: Str) -> Result[Unit, Error] {
  let entry = dir / "disk.xsh"
  let output = dir / f"{label}.json"
  let runtime = env.get("DL_XSH") ?? ""
  let launch = ["env", f"TOOL_XSH={runtime}", f"TOOL_DISK_ENTRY={entry.display()}", "sh", "../../tool", "disk", "qualify", "--verify-only", "--report", output.display(), "disk99"]
  let before = (dir / "media.img").read_bytes()?
  let result = run.capture --text sh -c "printf 'VERIFY disk99\\n' | \"$@\"" verify @launch
  let clean = expected == ""
  if result.status.exit_code()? != (if clean { 0 } else { 1 }) {
    fail f"{label}: {result.stdout} {result.stderr}"
  }
  assert (dir / "media.img").read_bytes()? == before
  let status = if clean { "PASS" } else { "FAIL" }
  assert f"OVERALL (disk99): {status}" in result.stdout
  let doc = json.decode(output.read_text()?)?.require(Document)?
  assert doc.passed == clean
  assert doc.disks.len() == 1
  assert doc.disks[0].passed == clean
  let results = doc.disks[0].results
  assert !results.is_empty()
  let last = results[results.len() - 1]
  assert last.passed == clean
  if clean {
    assert results.len() == 2
    assert results[0].passed
    assert last.failure == null
  } else {
    assert expected in (last.failure ?? "")
  }
  Ok()
}

test test_qualification_cli_verdict { |ctx|
  for sector in [512, 4096] {
    let dir = test.temp_dir(ctx, name: f"cli-{sector}")?
    for module in ["disk", "diskio", "helptexts", "integrity", "model", "report", "safety", "shred", "workloads"] {
      let file = f"{module}.xsh"
      (dir / file).write(Path(file).read_bytes()?)?
    }
    (dir / "backend.xsh").write(p"fixtures/image_backend.xsh".read_bytes()?)?
    (dir / "sector").write(bytes.from_text(f"{sector}"))?
    let path = dir / "media.img"
    let total = 1048576 + 2 * sector
    let extents = workloads.full_capacity_extents(total, sector)
    if sector == 4096 {
      path.write(bytes.zero(total)?)?
      let entry = dir / "disk.xsh"
      let output = dir / "write.json"
      let runtime = env.get("DL_XSH") ?? ""
      let launch = ["env", f"TOOL_XSH={runtime}", f"TOOL_DISK_ENTRY={entry.display()}", "sh", "../../tool", "disk", "qualify", "--seconds", "1", "--report", output.display(), "disk99"]
      let result = run.capture --text sh -c "printf 'ERASE disk99\\n' | \"$@\"" qualify @launch
      if !result.status.ok {
        fail f"qualify: {result.stdout} {result.stderr}"
      }
      assert json.decode(output.read_text()?)?.require(Document)?.passed
    } else {
      let h = diskio.open_regular(path, writable: true, create: true)?
      let written = integrity.run_suite(h, path, "full-integrity", extents, test_nonce()?, false, sector)?
      diskio.close(h)?
      assert written.failure == null
    }
    let clean = path.read_bytes()?
    assert clean.len() == total
    verify_cli(dir, "clean", "")?
    tamper(path, sector - 512)?
    verify_cli(dir, "header", "header")?
    path.write(clean)?
    tamper(path, sector)?
    verify_cli(dir, "corrupt", "mismatch")?
    path.write(clean)?
    copy_block(path, sector, sector + 4096, sector)?
    verify_cli(dir, "alias", "mismatch")?
    path.write(clean)?
    let second = diskio.open_regular(path, writable: true, create: false)?
    let changed = integrity.run_suite(second, path, "full-integrity", [extents[1]], other_nonce()?, false, sector)?
    diskio.close(second)?
    assert changed.failure == null
    verify_cli(dir, "mixed", "mixed")?
    path.write(clean[..total - sector])?
    verify_cli(dir, "short", "short read")?
  }
}

test test_later_write_cannot_destroy_verified_data { |ctx|
  let path = test.temp_dir(ctx, name: "overlap")? / "data.bin"
  let h = diskio.open_regular(path, writable: true, create: true)?
  let first = workloads.NamedExtent(suffix: "-first", extent: workloads.Extent(offset: 0, size: 8192, block_size: 4096))
  let last = workloads.NamedExtent(suffix: "-last", extent: workloads.Extent(offset: 4096, size: 4096, block_size: 4096))
  let result = integrity.run_suite(h, path, "full-integrity", [first, last], test_nonce()?, false, 4096)?
  diskio.close(h)?
  assert result.failure != null
  assert result.first_mismatch_offset == 4096
}
