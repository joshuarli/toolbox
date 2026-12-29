use diskio

test test_regular_positioned_read_write_and_eof { |ctx|
  let dir = test.temp_dir(ctx, name: "diskio-regular")?
  let path = dir / "data.bin"
  let h = diskio.open_regular(path, writable: true, create: true)?
  assert diskio.write_at(h, 0, bytes.from_text("hello world"))? == 11
  assert diskio.read_at(h, 6, 5)? == bytes.from_text("world")
  assert diskio.read_at(h, 9, 100)?.len() == 2
  assert diskio.read_at(h, 100, 5)?.len() == 0
  assert diskio.size(h)? == 11
  let id = diskio.identity(h)?
  assert id.ino > 0
  diskio.flush(h, path)?
  diskio.close(h)?
  assert diskio.read_at(h, 0, 1) is Err(_)
}

test test_read_only_handle_refuses_writes { |ctx|
  let dir = test.temp_dir(ctx, name: "diskio-readonly")?
  let path = dir / "data.bin"
  path.write(bytes.from_text("data"))?
  let h = diskio.open_regular(path, writable: false, create: false)?
  assert diskio.write_at(h, 0, bytes.from_text("x")) is Err(_)
  assert diskio.read_at(h, 0, 4)? == bytes.from_text("data")
  diskio.close(h)?
  let fd = diskio.open_raw(path, writable: false, direct: false)?
  assert diskio.write_at(fd, 0, bytes.from_text("x")) is Err(_)
  diskio.close(fd)?
}

test test_raw_fd_positioned_io_on_regular_file { |ctx|
  let dir = test.temp_dir(ctx, name: "diskio-rawfd")?
  let path = dir / "data.bin"
  path.write(bytes.zero(4096)?)?
  let h = diskio.open_raw(path, writable: true, direct: false)?
  assert diskio.write_at(h, 0, bytes.zero(4096)?)? == 4096
  assert diskio.write_at(h, 4096, bytes.from_text("tail"))? == 4
  assert diskio.read_at(h, 4096, 4)? == bytes.from_text("tail")
  assert diskio.read_at(h, 4090, 100)?.len() == 10
  assert diskio.size(h)? == 4100
  diskio.flush(h, path)?
  diskio.close(h)?
  assert diskio.close(h) is Err(_)
}

test test_direct_alignment_is_enforced_before_host_io { |ctx|
  let dir = test.temp_dir(ctx, name: "diskio-direct")?
  let path = dir / "data.bin"
  let h = diskio.open_regular(path, writable: true, create: true)?
  assert diskio.write_at(h, 0, bytes.zero(1024)?)? == 1024
  assert diskio.read_at(h, 0, 100, alignment: 512) is Err(diskio.IoError.Misaligned { .. })
  assert diskio.read_at(h, 6, 512, alignment: 512) is Err(diskio.IoError.Misaligned { .. })
  assert diskio.write_at(h, 512, bytes.from_text("x"), alignment: 512) is Err(diskio.IoError.Misaligned { .. })
  assert diskio.size(h)? == 1024
  assert diskio.check_aligned(512, 512, 512) == Ok(())
  assert diskio.check_aligned(0, 4096, 4096) == Ok(())
  assert diskio.check_aligned(4096, 512, 4096) is Err(diskio.IoError.Misaligned { .. })
  diskio.close(h)?
}

test test_deadline_cancels_before_transfer { |ctx|
  let dir = test.temp_dir(ctx, name: "diskio-deadline")?
  let path = dir / "data.bin"
  let h = diskio.open_regular(path, writable: true, create: true)?
  assert diskio.write_at(h, 0, bytes.zero(2048)?)? == 2048
  let past = time.monotonic()? - 1
  assert diskio.read_at(h, 0, 512, deadline_ns: past) is Err(diskio.IoError.Cancelled { .. })
  let fd = diskio.open_raw(path, writable: false, direct: false)?
  assert diskio.read_at(fd, 0, 512, deadline_ns: past) is Err(diskio.IoError.Cancelled { .. })
  diskio.close(fd)?
  diskio.close(h)?
}

test test_seek_and_flush_failures_surface { |ctx|
  let nullh = diskio.open_raw(p"/dev/null", writable: false, direct: false)?
  assert diskio.read_at(nullh, 0, 512)?.len() == 0
  assert diskio.flush(nullh, p"/nonexistent-tool-disk-flush-target") is Err(_)
  diskio.close(nullh)?
}

test test_crc32c_known_value {
  assert hash.crc32c(bytes.from_text("123456789")) == 3808858755
  assert hash.crc32c(bytes.from_text("world")) == 833257806
}

test test_full_device_write_failure_surfaces {
  match diskio.open_raw(p"/dev/full", writable: true, direct: false) {
    Ok(h) => {
      assert diskio.write_at(h, 0, bytes.from_text("x")) is Err(_)
      diskio.close(h)?
    }
    Err(_) => {
      assert diskio.open_raw(p"/dev/full", writable: true, direct: false) is Err(_)
    }
  }
}

test test_direct_open_platform_behavior { |ctx|
  let dir = test.temp_dir(ctx, name: "diskio-direct-open")?
  let path = dir / "data.bin"
  path.write(bytes.zero(4096)?)?
  match diskio.open_raw(path, writable: true, direct: true) {
    Ok(h) => {
      assert diskio.write_at(h, 0, bytes.zero(4096)?, alignment: 4096)? == 4096
      assert diskio.read_at(h, 0, 4096, alignment: 4096)?.len() == 4096
      diskio.close(h)?
    }
    Err(e) => {
      assert e.message != ""
    }
  }
}

test test_flush_tolerates_device_sync_unsupported { |ctx|
  let dir = test.temp_dir(ctx, name: "flush-dev")?
  let path = dir / "data.bin"
  let h = diskio.open_regular(path, writable: true, create: true)?
  let _ = diskio.write_at(h, 0, bytes.zero(512)?)?
  match diskio.flush(h, path) {
    Ok(_) => {}
    Err(e) => {
      fail f"regular-file flush failed: {e.message}"
    }
  }
  diskio.close(h)?
  let devnull = diskio.open_raw(p"/dev/null", writable: true, direct: false)?
  match diskio.flush(devnull, p"/dev/null") {
    Ok(_) => {}
    Err(e) => {
      fail f"device flush should be tolerated: {e.message}"
    }
  }
  diskio.close(devnull)?
}
