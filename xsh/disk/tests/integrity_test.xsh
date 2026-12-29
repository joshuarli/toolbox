use diskio
use integrity
use workloads

test test_pattern_crc_parity {
  assert hash.crc32c(integrity.pattern_block(42, 0, 512)?) == 664893549
  assert hash.crc32c(integrity.pattern_block(42, 4096, 512)?) == 664893549
  assert hash.crc32c(integrity.pattern_block(987654321, 1048576, 4096)?) == 1577438421
  assert hash.crc32c(integrity.pattern_block(7, 63999836160, 163840)?) == 2771547672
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

test test_full_integrity_write_verify { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-full")?
  let path = dir / "data.bin"
  let total = 1048576 + 512
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let result = integrity.run_suite(h, path, "full-integrity", extents, 42, false, 512)?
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

test test_verify_only_detects_corruption { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-corrupt")?
  let path = dir / "data.bin"
  let total = 2097664
  let h = diskio.open_regular(path, writable: true, create: true)?
  let extents = workloads.full_capacity_extents(total, 512)
  let written = integrity.run_suite(h, path, "full-integrity", extents, 7, false, 512)?
  assert written.failure == null
  diskio.close(h)?
  tamper(path, 0)?
  tamper(path, 1048576)?
  tamper(path, 2097152)?
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let checked = integrity.run_suite(ro, path, "verify-only", extents, 7, true, 512)?
  assert checked.failure == null
  assert checked.write_bytes == 0
  assert checked.mismatches == 3
  assert checked.first_mismatch_offset == 0
  diskio.close(ro)?
}

test test_sampled_integrity_on_sparse_file { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-sampled")?
  let path = dir / "data.bin"
  let total = 2148007936
  let sampled = workloads.sampled_extents(total, 512)
  let h = diskio.open_regular(path, writable: true, create: true)?
  let result = integrity.run_suite(h, path, "sampled-integrity", sampled, 99, false, 512)?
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
  let result = integrity.run_suite(h, path, "full-integrity", extents, 42, false, 512, deadline_ns: -1)?
  assert result.failure == "cancelled"
  assert result.read_bytes == 0
  diskio.close(h)?
}

test test_flush_failure_surfaces { |ctx|
  let dir = test.temp_dir(ctx, name: "integrity-flush")?
  let path = dir / "data.bin"
  path.write(bytes.zero(4096)?)?
  let h = diskio.open_raw(path, writable: true, direct: false)?
  let extents = [workloads.NamedExtent(suffix: "", extent: workloads.Extent(offset: 0, size: 4096, block_size: 512))]
  let result = integrity.run_suite(h, dir / "missing.bin", "full-integrity", extents, 42, false, 512)?
  assert result.failure != null
  assert "flush" in (result.failure ?? "")
  diskio.close(h)?
}
