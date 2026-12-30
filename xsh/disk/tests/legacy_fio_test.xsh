use diskio
use integrity
use workloads

proc verify_fixture(path: Path, extent: workloads.Extent) -> Result[integrity.IntegrityResult, Error] {
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let named = [workloads.NamedExtent(suffix: "", extent: extent)]
  let checked = integrity.run_suite(ro, path, "verify-only", named, bytes.zero(0)?, true, 512)?
  diskio.close(ro)?
  Ok(checked)
}

test test_legacy_fio_full_fixture_verifies { |ctx|
  let extent = workloads.Extent(offset: 0, size: 4194304, block_size: 1048576)
  let checked = verify_fixture(p"fixtures/legacy/full.bin", extent)?
  assert checked.failure == null
  assert checked.mismatches == 0
  assert checked.io_errors == 0
  assert checked.read_bytes == 4194304
  assert checked.write_bytes == 0
}

test test_legacy_fio_tail_fixture_verifies { |ctx|
  let extent = workloads.Extent(offset: 0, size: 4096, block_size: 512)
  let checked = verify_fixture(p"fixtures/legacy/tail.bin", extent)?
  assert checked.failure == null
  assert checked.mismatches == 0
  assert checked.read_bytes == 4096
}

test test_legacy_fio_sampled_fixture_verifies { |ctx|
  let extent = workloads.Extent(offset: 1048576, size: 2097152, block_size: 1048576)
  let checked = verify_fixture(p"fixtures/legacy/sampled.bin", extent)?
  assert checked.failure == null
  assert checked.mismatches == 0
  assert checked.read_bytes == 2097152
}

test test_legacy_fio_wrong_extent_offset_refused { |ctx|
  let extent = workloads.Extent(offset: 0, size: 2097152, block_size: 1048576)
  let checked = verify_fixture(p"fixtures/legacy/sampled.bin", extent)?
  assert checked.failure != null
  assert "unrecognized" in (checked.failure ?? "")
}

test test_legacy_fio_data_corruption_detected { |ctx|
  let dir = test.temp_dir(ctx, name: "legacy-corrupt-data")?
  let path = dir / "full.bin"
  path.write((p"fixtures/legacy/full.bin").read_bytes()?)?
  let h = diskio.open_regular(path, writable: true, create: false)?
  let one = diskio.read_at(h, 1000, 1)?
  let flipped = bytes.from_ints([255 - (one.byte_at(0) ?? 0)])?
  let _ = diskio.write_at(h, 1000, flipped)?
  diskio.close(h)?
  let extent = workloads.Extent(offset: 0, size: 4194304, block_size: 1048576)
  let checked = verify_fixture(path, extent)?
  assert checked.mismatches >= 1
  assert checked.failure != null
  assert checked.first_mismatch_offset == 0
}

test test_legacy_fio_header_corruption_detected { |ctx|
  let dir = test.temp_dir(ctx, name: "legacy-corrupt-hdr")?
  let path = dir / "full.bin"
  path.write((p"fixtures/legacy/full.bin").read_bytes()?)?
  let h = diskio.open_regular(path, writable: true, create: false)?
  let _ = diskio.write_at(h, 10, bytes.from_ints([0])?)?
  diskio.close(h)?
  let extent = workloads.Extent(offset: 0, size: 4194304, block_size: 1048576)
  let checked = verify_fixture(path, extent)?
  assert checked.mismatches >= 1
  assert checked.failure != null
  assert checked.first_mismatch_offset == 0
}

test test_legacy_fio_verify_is_read_only { |ctx|
  let path = p"fixtures/legacy/full.bin"
  let before = path.read_bytes()?
  let extent = workloads.Extent(offset: 0, size: 4194304, block_size: 1048576)
  let checked = verify_fixture(path, extent)?
  assert checked.failure == null
  let after = path.read_bytes()?
  assert before == after
}
