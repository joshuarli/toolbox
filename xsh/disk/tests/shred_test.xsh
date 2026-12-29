use diskio
use model
use safety
use shred

test test_confirmations {
  assert shred.shred_prompt("disk7") == "Type exactly 'SHRED disk7' to continue: "
  assert shred.recover_prompt("sdb") == "Type exactly 'RECOVER ATA sdb' to continue: "
  assert shred.confirmation_matches("SHRED disk7", "SHRED disk7")
  assert !shred.confirmation_matches("SHRED disk7", "SHRED disk8")
  assert !shred.confirmation_matches("SHRED disk7", "shred disk7")
}

test test_plan_naive_ranges {
  assert shred.plan_naive_ranges(1000, 512, [], 42) is Err(_)
  let partitions = [safety.Range(start: 0, size: 524288)]
  let planned = shred.plan_naive_ranges(1048576, 512, partitions, 42)?
  assert !planned.is_empty()
  assert planned[0].start == 0
  let last = planned[planned.len() - 1]
  assert last.start + last.size == 1048576
  var previous_end = -1
  for range in planned {
    assert range.start % 512 == 0
    assert range.size % 512 == 0
    assert range.start > previous_end
    previous_end = range.start + range.size
  }
  let repeated = shred.plan_naive_ranges(1048576, 512, partitions, 42)?
  assert repeated.len() == planned.len()
  assert repeated[0].start == planned[0].start
  let bad = [safety.Range(start: 100, size: 512)]
  assert shred.plan_naive_ranges(1048576, 512, bad, 42) is Err(_)
}

proc identify_bytes(security: Int, first_word: Int) -> Result[Bytes, Error] {
  var words: List[Int] = []
  for _ in range(256) {
    words += [0]
  }
  words = [first_word] + words[1..]
  words = words[..82] + [1] + words[83..]
  words = words[..85] + [1] + words[86..]
  words = words[..90] + [68] + words[91..]
  words = words[..128] + [security] + words[129..]
  let serial_raw = bytes.from_text("NA0EZ59T            ")
  let model_raw = bytes.from_text("ST9500325AS                             ")
  for i in range(10) {
    let word = (serial_raw.byte_at(i * 2) ?? 0) * 256 + (serial_raw.byte_at(i * 2 + 1) ?? 0)
    words = words[..10 + i] + [word] + words[11 + i..]
  }
  for i in range(20) {
    let word = (model_raw.byte_at(i * 2) ?? 0) * 256 + (model_raw.byte_at(i * 2 + 1) ?? 0)
    words = words[..27 + i] + [word] + words[28 + i..]
  }
  var values: List[Int] = []
  for word in words {
    values += [word % 256, word / 256]
  }
  bytes.from_ints(values)
}

test test_parse_identify {
  let data = identify_bytes(33, 3162)?
  let identity = shred.parse_identify(data)?
  assert identity.model == "ST9500325AS"
  assert identity.serial == "NA0EZ59T"
  assert identity.smart_supported
  assert identity.smart_enabled
  assert identity.enhanced_erase_minutes == 68
  assert shred.security_supported(identity)
  assert shred.enhanced_erase_supported(identity)
  assert !shred.security_enabled(identity)
  assert !shred.security_frozen(identity)
  assert shred.parse_identify(bytes.zero(100)?) is Err(_)
  let invalid = identify_bytes(33, 0)?
  assert shred.parse_identify(invalid) is Err(_)
}

test test_validate_enhanced_erase {
  let frozen = shred.parse_identify(identify_bytes(41, 3162)?)?
  assert shred.validate_enhanced_erase(frozen) is Err(_)
  let unsupported = shred.parse_identify(identify_bytes(0, 3162)?)?
  assert shred.validate_enhanced_erase(unsupported) is Err(_)
  let enabled = shred.parse_identify(identify_bytes(35, 3162)?)?
  assert shred.validate_enhanced_erase(enabled) is Err(_)
  let clean = shred.parse_identify(identify_bytes(33, 3162)?)?
  assert shred.validate_enhanced_erase(clean) == Ok(())
  assert shred.erase_timeout_seconds(null) == 18000
  assert shred.erase_timeout_seconds(68) == 7680
  assert shred.erase_timeout_seconds(100000) == 43200
}

test test_ata_cdb_and_password_vectors {
  let identify = shred.ata_cdb(236, 4, 0, 0, 0, true, true, false)?
  assert identify == bytes.from_ints([133, 8, 14, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 236, 0])?
  let erase = shred.ata_cdb(244, 5, 0, 0, 0, false, true, false)?
  assert erase == bytes.from_ints([133, 10, 6, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 244, 0])?
  let smart = shred.ata_cdb(176, 3, 218, 79, 194, false, false, false)?
  assert smart == bytes.from_ints([133, 6, 0, 0, 218, 0, 0, 0, 0, 0, 79, 0, 194, 0, 176, 0])?
  let sense = bytes.from_ints([114, 0, 0, 0, 0, 0, 0, 14, 9, 12, 0, 0, 0, 0, 0, 0, 0, 79, 0, 194, 0, 64])?
  let registers = shred.parse_registers(sense)
  if registers != null {
    assert registers.status == 64
    assert registers.error == 0
    assert registers.lba_mid == 79
    assert registers.lba_high == 194
  } else {
    fail "expected ATA registers"
  }
  assert shred.parse_registers(bytes.from_text("x")) == null
  let enhanced = shred.password_data("ToolboxDiskErase", enhanced: true)?
  assert enhanced.len() == 512
  assert enhanced.byte_at(0) == 2
  assert enhanced.byte_at(1) == 0
  assert enhanced[2..18] == bytes.from_text("ToolboxDiskErase")
  assert enhanced[18..512] == bytes.zero(494)?
  let plain = shred.password_data("ToolboxDiskErase", enhanced: false)?
  assert plain.byte_at(0) == 0
  assert shred.password_data("abcdefghijklmnopqrstuvwxyzabcdefg", enhanced: false) is Err(_)
}

proc sample_target(path: Path, total: Int) -> Result[safety.Target, Error] {
  let raw = json.decode(f"""{{\"DeviceIdentifier\": \"disk7\", \"DeviceNode\": \"/dev/disk7\", \"WholeDisk\": true, \"Writable\": true, \"WritableMedia\": true, \"Internal\": false, \"TotalSize\": {total}, \"DeviceBlockSize\": 512}}""")?
  let info = model.from_json(raw)?
  Ok(safety.Target(info: info, attachment_id: 70))
}

test test_execute_naive_scratches_edges { |ctx|
  let dir = test.temp_dir(ctx, name: "shred-naive")?
  let path = dir / "data.bin"
  let total = 1048576
  let h = diskio.open_regular(path, writable: true, create: true)?
  let filler = bytes.from_ints([255])?.repeat(total)?
  let _ = diskio.write_at(h, 0, filler)?
  let target = sample_target(path, total)?
  let ranges = shred.plan_naive_ranges(total, 512, [], 42)?
  let result = shred.execute_naive(h, "macos", target, ranges, path, false)?
  assert result.failure == null
  var expected = 0
  for range in ranges {
    expected += range.size
  }
  assert result.written == expected
  let head = diskio.read_at(h, 0, 4096)?
  assert hash.crc32c(head) != hash.crc32c(bytes.zero(4096)?)
  let tail = diskio.read_at(h, total - 4096, 4096)?
  assert hash.crc32c(tail) != hash.crc32c(bytes.zero(4096)?)
  diskio.close(h)?
}

test test_execute_overwrite_zeroes_and_verifies { |ctx|
  let dir = test.temp_dir(ctx, name: "shred-overwrite")?
  let path = dir / "data.bin"
  let total = 524288
  let h = diskio.open_regular(path, writable: true, create: true)?
  let filler = bytes.from_ints([255])?.repeat(total)?
  let _ = diskio.write_at(h, 0, filler)?
  let target = sample_target(path, total)?
  let result = shred.execute_overwrite(h, "macos", target, path, false)?
  assert result.failure == null
  assert result.error_count == 0
  assert result.written == total
  let all = diskio.read_at(h, 0, total)?
  assert hash.crc32c(all) == hash.crc32c(bytes.zero(total)?)
  diskio.close(h)?
  let ro = diskio.open_regular(path, writable: false, create: false)?
  let refused = shred.execute_overwrite(ro, "macos", target, path, false)?
  assert refused.failure != null
  diskio.close(ro)?
}
