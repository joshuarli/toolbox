use macos
use safety

test test_root_backing_apfs_and_parent {
  let root = json.decode("""{"DeviceIdentifier": "disk9s1s1", "ParentWholeDisk": "disk9", "APFSContainerReference": "disk9"}""")?
  let apfs = json.decode("""{"Containers": [{"ContainerReference": "disk9", "PhysicalStores": [{"DeviceIdentifier": "disk7s2", "Size": 1000000}], "Volumes": [{"DeviceIdentifier": "disk9s1"}]}]}""")?
  assert macos.root_backing_from_plists(root, apfs) == ["disk7"]
  let parent_root = json.decode("""{"DeviceIdentifier": "disk5s2", "ParentWholeDisk": "disk5"}""")?
  assert macos.root_backing_from_plists(parent_root, null) == ["disk5"]
}

test test_root_backing_fails_closed {
  let root = json.decode("""{"DeviceIdentifier": "disk9s1", "APFSContainerReference": "disk9"}""")?
  let empty_stores = json.decode("""{"Containers": [{"ContainerReference": "disk9", "PhysicalStores": [], "Volumes": [{"DeviceIdentifier": "disk9s1"}]}]}""")?
  assert macos.root_backing_from_plists(root, empty_stores) == []
  assert macos.root_backing_from_plists(root, null) == []
  for bad_apfs in [
    """{"Containers": [{"ContainerReference": "disk9", "PhysicalStores": [{"DeviceIdentifier": "disk0s2"}, {"DeviceIdentifier": null}], "Volumes": [{"DeviceIdentifier": "disk9s1"}]}]}""",
    """{"Containers": [{"ContainerReference": "disk9", "PhysicalStores": [{"DeviceIdentifier": "disk0s2"}, "disk5s2"], "Volumes": [{"DeviceIdentifier": "disk9s1"}]}]}""",
    """{"Containers": [{"ContainerReference": "disk9", "PhysicalStores": [{"DeviceIdentifier": "disk0s2"}, {"DeviceIdentifier": "not-a-disk"}], "Volumes": [{"DeviceIdentifier": "disk9s1"}]}]}""",
    """{"Containers": [{"ContainerReference": "disk9", "PhysicalStores": [{"DeviceIdentifier": "disk0s2"}, {"DeviceIdentifier": "disk0p2"}], "Volumes": [{"DeviceIdentifier": "disk9s1"}]}]}""",
    """{"Containers": [{"ContainerReference": "disk9", "PhysicalStores": [{"DeviceIdentifier": "disk0s2"}, {"DeviceIdentifier": 42}], "Volumes": [{"DeviceIdentifier": "disk9s1"}]}]}""",
  ] {
    let apfs = json.decode(bad_apfs)?
    assert macos.root_backing_from_plists(root, apfs) == []
  }
  let good = json.decode("""{"Containers": [{"ContainerReference": "disk9", "PhysicalStores": [{"DeviceIdentifier": "disk0s2"}, {"DeviceIdentifier": "disk5s2"}], "Volumes": [{"DeviceIdentifier": "disk9s1"}]}]}""")?
  let resolved = macos.root_backing_from_plists(root, good)
  assert resolved.len() == 2 and "disk0" in resolved and "disk5" in resolved
}

test test_whole_disk_for_apfs_identifier {
  assert macos.whole_disk_for_apfs_identifier("disk9s1s1") == "disk9"
  assert macos.whole_disk_for_apfs_identifier("disk5") == "disk5"
  assert macos.whole_disk_for_apfs_identifier("disk0p2") == null
  assert macos.whole_disk_for_apfs_identifier("") == null
  assert macos.whole_disk_for_apfs_identifier("sdb1") == null
}

test test_registry_entry_from_ioreg {
  let entries = json.decode("""[{"BSD Name": "disk7", "Whole": true, "IORegistryEntryID": 70}, {"BSD Name": "disk7s1", "Whole": false, "IORegistryEntryID": 71}]""")?
  assert macos.registry_entry_from_ioreg(entries, "disk7")? == 70
  let empty = json.decode("""[]""")?
  assert macos.registry_entry_from_ioreg(empty, "disk7") is Err(_)
  let dup = json.decode("""[{"BSD Name": "disk7", "Whole": true, "IORegistryEntryID": 70}, {"BSD Name": "disk7", "Whole": true, "IORegistryEntryID": 70}]""")?
  assert macos.registry_entry_from_ioreg(dup, "disk7") is Err(_)
  let missing_id = json.decode("""[{"BSD Name": "disk7", "Whole": true}]""")?
  assert macos.registry_entry_from_ioreg(missing_id, "disk7") is Err(_)
}

test test_partition_ranges_from_ioreg {
  let entries = json.decode("""[{"BSD Name": "disk4s1", "Base": 4096, "Size": 8192}, {"BSD Name": "disk4s1s2", "Base": 1, "Size": 2}, {"BSD Name": "disk40s1", "Base": 3, "Size": 4}]""")?
  assert macos.partition_ranges_from_ioreg(entries, "disk4")? == [safety.Range(start: 4096, size: 8192)]
  let missing = json.decode("""[{"BSD Name": "disk4s1", "Size": 8192}]""")?
  assert macos.partition_ranges_from_ioreg(missing, "disk4") is Err(_)
  let not_list = json.decode("""{}""")?
  assert macos.partition_ranges_from_ioreg(not_list, "disk4") is Err(_)
}
