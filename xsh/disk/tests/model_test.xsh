use model

test test_normalize_accepts_whole_disks {
  assert model.normalize_disk("disk7") == Ok("disk7")
  assert model.normalize_disk("/dev/disk7") == Ok("disk7")
  assert model.normalize_disk("sdb") == Ok("sdb")
  assert model.normalize_disk("/dev/sdb") == Ok("sdb")
  assert model.normalize_disk("nvme0n1") == Ok("nvme0n1")
  assert model.normalize_disk("/dev/mmcblk0") == Ok("mmcblk0")
  assert model.normalize_disk(" mmcblk0 ") == Ok("mmcblk0")
}

test test_normalize_refuses_partitions_and_raw_paths {
  assert model.normalize_disk("disk7s1") is Err(model.ModelError.Invalid { .. })
  assert model.normalize_disk("/dev/sdb1") is Err(model.ModelError.Invalid { .. })
  assert model.normalize_disk("nvme0n1p1") is Err(model.ModelError.Invalid { .. })
  assert model.normalize_disk("mmcblk0p1") is Err(model.ModelError.Invalid { .. })
  assert model.normalize_disk("/dev/rdisk7") is Err(model.ModelError.Invalid { .. })
  assert model.normalize_disk("bogus") is Err(model.ModelError.Invalid { .. })
  assert model.normalize_disk("") is Err(model.ModelError.Invalid { .. })
}

test test_format_size_matches_python {
  assert model.format_size(64000000000) == "64.00 GB (59.60 GiB)"
  assert model.format_size(1990197248) == "1.99 GB (1.85 GiB)"
  assert model.format_size(0) == "0.00 GB (0.00 GiB)"
  assert model.format_size(1048576) == "0.00 GB (0.00 GiB)"
}

test test_from_json_defaults_and_refusals {
  let raw = json.decode("""{"DeviceIdentifier": "disk7", "WholeDisk": true, "Writable": true, "WritableMedia": true, "Internal": false, "TotalSize": 64000000000, "DeviceBlockSize": 512}""")?
  match model.from_json(raw) {
    Ok(info) => {
      assert info.identifier == "disk7"
      assert info.device_node == "/dev/disk7"
      assert info.raw_node == "/dev/rdisk7"
      assert info.writable
      assert info.internal == false
      assert info.ejectable == null
      assert info.mounted == null
      assert model.is_removable_or_external(info)
      assert model.validate_erasable(info, ["disk7"], []) == null
    }
    Err(e) => { fail e.message }
  }
  let missing = json.decode("""{"WholeDisk": true}""")?
  assert model.from_json(missing) is Err(_)
}

test test_validate_readable_geometry_and_membership {
  let raw = json.decode("""{"DeviceIdentifier": "disk7", "WholeDisk": true, "TotalSize": 1000, "DeviceBlockSize": 512}""")?
  match model.from_json(raw) {
    Ok(info) => {
      assert model.validate_readable(info, ["disk7"]) == "reported invalid geometry for disk7"
      assert model.validate_readable(info, ["disk8"]) == "disk7 is not a physical whole disk"
    }
    Err(e) => { fail e.message }
  }
}
