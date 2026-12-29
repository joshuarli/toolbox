use model
use safety

test test_whole_disk_for_identifier {
  assert model.whole_disk_for_identifier("disk7s1") == "disk7"
  assert model.whole_disk_for_identifier("disk7") == "disk7"
  assert model.whole_disk_for_identifier("disk9s1s1") == "disk9"
  assert model.whole_disk_for_identifier("nvme0n1p2") == "nvme0n1"
  assert model.whole_disk_for_identifier("mmcblk0p1") == "mmcblk0"
  assert model.whole_disk_for_identifier("sdb1") == "sdb"
  assert model.whole_disk_for_identifier("bogus") == null
  assert model.whole_disk_for_identifier("disk7x") == null
  assert model.whole_disk_for_identifier("") == null
}

test test_mounted_volumes_partition_and_apfs {
  let part = json.decode("""{"AllDisksAndPartitions": [{"DeviceIdentifier": "disk7", "Partitions": [{"DeviceIdentifier": "disk7s1", "MountPoint": "/Volumes/CARD"}]}]}""")?
  assert safety.mounted_volumes_from_list(part, "disk7")? == ["disk7s1"]
  let apfs = json.decode("""{"AllDisksAndPartitions": [{"DeviceIdentifier": "disk7", "Partitions": [{"DeviceIdentifier": "disk7s1"}]}, {"DeviceIdentifier": "disk8", "APFSPhysicalStores": [{"DeviceIdentifier": "disk7s1"}], "APFSVolumes": [{"DeviceIdentifier": "disk8s1", "MountPoint": "/Volumes/CARD"}]}]}""")?
  assert safety.mounted_volumes_from_list(apfs, "disk7")? == ["disk8s1"]
  let clean = json.decode("""{"AllDisksAndPartitions": [{"DeviceIdentifier": "disk7", "Partitions": [{"DeviceIdentifier": "disk7s1"}]}]}""")?
  assert safety.mounted_volumes_from_list(clean, "disk7")? == []
  assert safety.mounted_volumes_from_list(clean, "disk9") is Err(_)
}

test test_mounted_volumes_unreadable_evidence_fails_closed {
  for raw_text in [
    "null",
    "[]",
    """["disk7"]""",
    """{"AllDisksAndPartitions": [{"DeviceIdentifier": "disk7", "Partitions": "none"}]}""",
    """{"AllDisksAndPartitions": [{"DeviceIdentifier": "disk7"}, {"DeviceIdentifier": "disk8", "APFSPhysicalStores": [{}]}]}""",
    """{"AllDisksAndPartitions": [{"DeviceIdentifier": "disk7"}, {"DeviceIdentifier": "disk8", "APFSPhysicalStores": [{"DeviceIdentifier": "disk7s1"}]}]}""",
  ] {
    let raw = json.decode(raw_text)?
    assert safety.mounted_volumes_from_list(raw, "disk7") is Err(_)
  }
}

test test_physical_from_list {
  let ok = json.decode("""{"WholeDisks": ["disk0", "disk4"]}""")?
  assert safety.physical_from_list(ok)? == ["disk0", "disk4"]
  let missing = json.decode("""{}""")?
  assert safety.physical_from_list(missing) is Err(_)
  let empty = json.decode("""{"WholeDisks": []}""")?
  assert safety.physical_from_list(empty) is Err(_)
  let non_str = json.decode("""{"WholeDisks": [42]}""")?
  assert safety.physical_from_list(non_str) is Err(_)
}

proc sample_info(media: Str) -> Result[model.DiskInfo, Error] {
  let raw = json.decode(f"""{{\"DeviceIdentifier\": "disk7", "DeviceNode": "/dev/disk7", "WholeDisk": true, "Writable": true, "WritableMedia": true, "Internal": false, "MediaName": "{media}", "BusProtocol": "USB", "TotalSize": 64000000000, "DeviceBlockSize": 512, "Mounted": false}}""")?
  model.from_json(raw)
}

test test_check_same_disk_binds_attachment {
  let info = sample_info("Reader Media")?
  let target = safety.Target(info: info, attachment_id: 70)
  assert safety.check_same_disk(target, info, 70) == null
  assert safety.check_same_disk(target, info, 71) == "disk7 is no longer the disk that was selected"
  let swapped = sample_info("Other Media")?
  assert safety.check_same_disk(target, swapped, 70) == "disk7 is no longer the disk that was selected"
}

test test_check_unmounted {
  let info = sample_info("Reader Media")?
  assert safety.check_unmounted(info, []) == null
  assert safety.check_unmounted(info, ["disk7s1"]) == "disk7 has mounted volumes (disk7s1); refusing raw access"
  let raw = json.decode("""{"DeviceIdentifier": "disk7", "WholeDisk": true, "TotalSize": 64000000000, "DeviceBlockSize": 512}""")?
  match model.from_json(raw) {
    Ok(unknown) => { assert safety.check_unmounted(unknown, []) == "disk7 is not proven unmounted; refusing raw access" },
    Err(e) => { fail e.message }
  }
}
