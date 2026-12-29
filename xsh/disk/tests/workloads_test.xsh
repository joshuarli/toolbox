use diskio
use workloads

test test_benchmark_builders {
  let reads = workloads.read_benchmarks(30)
  assert reads.len() == 2
  assert reads[0].name == "seq-read-1m"
  assert reads[0].direction == workloads.Read
  assert reads[0].block_size == 1048576
  assert reads[0].seconds == 30
  assert reads[0].continue_on_error
  assert reads[1].name == "rand-read-4k"
  assert reads[1].block_size == 4096
  let writes = workloads.write_benchmarks(30)
  assert writes.len() == 3
  assert writes[2].name == "rand-70r30w-4k"
  assert writes[2].direction == workloads.RandMixed
  assert writes[2].mixed_read_pct == 70
  assert !writes[0].continue_on_error
}

test test_extent_planning {
  let full = workloads.full_capacity_extents(64000000000, 512)
  assert full.len() == 2
  assert full[0].suffix == ""
  assert full[0].extent.size == 63999836160
  assert full[0].extent.block_size == 1048576
  assert full[1].suffix == "-tail"
  assert full[1].extent.offset == 63999836160
  assert full[1].extent.size == 163840
  assert full[1].extent.block_size == 512
  let sampled = workloads.sampled_extents(107374182400, 512)
  assert sampled.len() == 20
  assert sampled[0].extent.offset == 0
  assert sampled[0].extent.size == 106954752
  assert sampled[19].extent.offset == 107267227648
  let small = workloads.sampled_extents(268435456, 512)
  assert small.len() == 1
  assert small[0].extent.size == 268435456
}

test test_prng_and_percentiles {
  assert workloads.normalize_seed(42) == 42
  assert workloads.normalize_seed(0) == 2147483646
  assert workloads.normalize_seed(-1) == 2147483645
  var state = 42
  var draws: List[Int] = []
  for _ in range(5) {
    let d = workloads.random_index(state, 256)
    state = d.state
    draws += [d.index]
  }
  assert draws == [118, 23, 149, 167, 178]
  let samples = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100]
  assert workloads.percentile(samples, 500) == 50
  assert workloads.percentile(samples, 990) == 100
  assert workloads.percentile(samples, 999) == 100
  assert workloads.percentile([], 500) == null
  let stats = workloads.summarize(1000000000, 1000, 1000000000, samples)
  assert stats.bytes_per_second == 1000000000
  assert stats.iops == 1000.0
  assert stats.latency_p50_ns == 50
}

proc make_file(path: Path, size: Int) -> Result[Unit, Error] {
  let h = diskio.open_regular(path, writable: true, create: true)?
  let zeros = bytes.zero(size)?
  let _ = diskio.write_at(h, 0, zeros)?
  diskio.close(h)
}

test test_finite_scan_exact_bytes { |ctx|
  let dir = test.temp_dir(ctx, name: "workloads-scan")?
  let path = dir / "data.bin"
  let total = 1048576 + 4096
  make_file(path, total)?
  let h = diskio.open_regular(path, writable: false, create: false)?
  var covered = 0
  for w in workloads.scan_workloads(total, 512) {
    let result = workloads.execute(h, w, total)?
    assert result.failure == null
    assert result.errors == 0
    assert result.read.bytes == w.block_size * (result.read.bytes / w.block_size)
    covered += result.read.bytes
    assert result.write.bytes == 0
  }
  assert covered == total
  diskio.close(h)?
}

test test_timed_random_and_mixed { |ctx|
  let dir = test.temp_dir(ctx, name: "workloads-timed")?
  let path = dir / "data.bin"
  make_file(path, 4194304)?
  let h = diskio.open_regular(path, writable: true, create: false)?
  let reads = workloads.read_benchmarks(1)
  let rand = reads[1]
  let seeded = workloads.Workload(name: rand.name, direction: rand.direction, block_size: rand.block_size, seconds: 1, extent: rand.extent, mixed_read_pct: rand.mixed_read_pct, seed: 42, continue_on_error: true)
  let r1 = workloads.execute(h, seeded, 4194304)?
  assert r1.failure == null
  assert r1.read.bytes > 0
  assert r1.elapsed_ns >= 900000000
  let writes = workloads.write_benchmarks(1)
  let mixed = writes[2]
  let mixed_seeded = workloads.Workload(name: mixed.name, direction: mixed.direction, block_size: mixed.block_size, seconds: 1, extent: mixed.extent, mixed_read_pct: mixed.mixed_read_pct, seed: 42, continue_on_error: mixed.continue_on_error)
  let r2 = workloads.execute(h, mixed_seeded, 4194304)?
  assert r2.failure == null
  assert r2.read.bytes > 0
  assert r2.write.bytes > 0
  diskio.close(h)?
}

test test_read_only_handle_fails_writes { |ctx|
  let dir = test.temp_dir(ctx, name: "workloads-readonly")?
  let path = dir / "data.bin"
  make_file(path, 1048576)?
  let h = diskio.open_regular(path, writable: false, create: false)?
  let w = workloads.write_benchmarks(1)[0]
  let result = workloads.execute(h, w, 1048576)?
  assert result.failure != null
  assert result.errors > 0
  diskio.close(h)?
}

test test_deadline_cancels_timed_workload { |ctx|
  let dir = test.temp_dir(ctx, name: "workloads-deadline")?
  let path = dir / "data.bin"
  make_file(path, 1048576)?
  let h = diskio.open_regular(path, writable: false, create: false)?
  let w = workloads.read_benchmarks(30)[0]
  let result = workloads.execute(h, w, 1048576, deadline_ns: -1)?
  assert result.failure == "cancelled"
  assert result.elapsed_ns < 10000000000
  diskio.close(h)?
}
