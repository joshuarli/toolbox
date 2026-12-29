use disk_linux
use model

test test_parse_mounts_and_root_backing {
  let text = "/dev/sda3 / ext4 rw 0 0\n/dev/sdb1 /media/My\\040Disk exfat rw 0 0\ntmpfs /run tmpfs rw 0 0\n"
  let mounts = disk_linux.parse_mounts(text)
  assert mounts.len() == 3
  assert mounts[1].mountpoint == "/media/My Disk"
  assert mounts[1].fstype == "exfat"
  assert disk_linux.root_backing_from_mounts(text) == ["sda"]
  assert disk_linux.root_backing_from_mounts("/dev/nvme0n1p2 / xfs rw 0 0\n") == ["nvme0n1"]
  assert disk_linux.root_backing_from_mounts("tmpfs / tmpfs rw 0 0\n") == []
}

test test_attachment_scheduler_transport_partitions {
  assert disk_linux.attachment_from_texts("26", null) == 26
  assert disk_linux.attachment_from_texts(null, "8:16") == 8000016
  assert disk_linux.attachment_from_texts(null, null) == null
  assert disk_linux.attachment_from_texts("junk", "8:16") == 8000016
  assert disk_linux.scheduler_from("[mq-deadline] none\n") == "mq-deadline"
  assert disk_linux.scheduler_from("none\n") == "none"
  assert disk_linux.transport_from("sdb", "/sys/devices/pci0000:00/usb1/1-1").protocol == "USB"
  assert disk_linux.transport_from("sdb", "/sys/devices/pci0000:00/usb1/1-1").internal == false
  assert disk_linux.transport_from("nvme0n1", "").protocol == "NVMe"
  assert disk_linux.transport_from("sda", "/sys/devices/ata1/host0").protocol == "SATA"
  assert disk_linux.transport_from("vda", "").protocol == "virtio"
  assert disk_linux.whole_disk_for_partition("sdb1") == "sdb"
  assert disk_linux.whole_disk_for_partition("nvme0n1p2") == "nvme0n1"
  assert disk_linux.whole_disk_for_partition("mmcblk0p1") == "mmcblk0"
  assert disk_linux.whole_disk_for_partition("sdb") == null
}

proc write_text(path: Path, text: Str) {
  path.parent().mkdir(parents: true)?
  path.write(text)?
}

test test_disk_info_from_fake_sysfs { |ctx|
  let root = test.temp_dir(ctx, name: "linux-sysfs")?
  let block_root = root / "block"
  let base = block_root / "sdb"
  write_text(base / "size", "7913471\n")?
  write_text(base / "queue" / "logical_block_size", "512\n")?
  write_text(base / "queue" / "rotational", "1\n")?
  write_text(base / "removable", "1\n")?
  write_text(base / "ro", "0\n")?
  write_text(base / "diskseq", "26\n")?
  write_text(base / "device" / "vendor", "SanDisk \n")?
  write_text(base / "device" / "model", "Cruzer\n")?
  write_text(base / "queue" / "scheduler", "[mq-deadline] none\n")?
  write_text(base / "sdb1" / "partition", "1\n")?
  write_text(base / "sdb1" / "size", "5586912\n")?
  write_text(base / "sdb1" / "start", "2048\n")?
  write_text(base / "sdb2" / "partition", "2\n")?
  write_text(base / "sdb2" / "size", "204800\n")?
  write_text(base / "sdb2" / "start", "5588992\n")?
  let mounts = [
    disk_linux.Mount(source: "/dev/sda3", mountpoint: "/", fstype: "ext4"),
    disk_linux.Mount(source: "/dev/sdb1", mountpoint: "/media/CLR_ISO", fstype: "iso9660"),
  ]
  let info = disk_linux.disk_info_from_sysfs("sdb", block_root, mounts, "")?
  assert info.identifier == "sdb"
  assert info.device_node == "/dev/sdb"
  assert info.raw_node == "/dev/sdb"
  assert info.total_size == 7913471 * 512
  assert info.block_size == 512
  assert info.whole_disk
  assert info.writable
  assert info.mounted == true
  assert info.io_scheduler == "mq-deadline"
  assert info.media_name == "SanDisk Cruzer"
  assert info.partitions.len() == 2
  assert info.partitions[0].identifier == "sdb1"
  assert info.partitions[0].size == 5586912 * 512
  assert info.partitions[0].mountpoint == "/media/CLR_ISO"
  assert info.partitions[0].filesystem == ""
  assert disk_linux.registry_entry_id("sdb", block_root)? == 26
  let ranges = disk_linux.partition_ranges("sdb", block_root)?
  assert ranges.len() == 2
  assert ranges[0].start == 2048 * 512
  let mounted = disk_linux.mounted_volumes("sdb", block_root, mounts)?
  assert mounted == ["sdb1"]
  assert disk_linux.mounted_volumes("sdz", block_root, mounts) is Err(_)
  assert disk_linux.disk_info_from_sysfs("sdb1", block_root, mounts, "") is Err(_)
  assert disk_linux.disk_info_from_sysfs("sdz", block_root, mounts, "") is Err(_)
}

test test_registry_dev_fallback { |ctx|
  let root = test.temp_dir(ctx, name: "linux-dev-fallback")?
  let block_root = root / "block"
  write_text(block_root / "sdc" / "dev", "8:32\n")?
  assert disk_linux.registry_entry_id("sdc", block_root)? == 8000032
}

test test_usb_link_speed_and_hub_path { |ctx|
  let root = test.temp_dir(ctx, name: "linux-usb")?
  let sys_root = root / "sys"
  let usb_devices = root / "usb-devices"
  let scsi_device = sys_root / "devices/pci0000:00/0000:00:1a.7/usb1/1-1/1-1.2/1-1.2:1.0/host8/target8:0:0/8:0:0:0"
  scsi_device.mkdir(parents: true)?
  write_text(scsi_device / "vendor", "USB\n")?
  write_text(scsi_device / "model", "Fash Disk\n")?
  let block_root = sys_root / "block"
  let base = block_root / "sdf"
  base.mkdir(parents: true)?
  fs.symlink(scsi_device, base / "device")?
  write_text(base / "size", "4096000\n")?
  write_text(base / "queue" / "logical_block_size", "512\n")?
  write_text(base / "queue" / "rotational", "1\n")?
  write_text(base / "removable", "1\n")?
  write_text(base / "ro", "0\n")?
  write_text(usb_devices / "1-1" / "product", "USB 2.0 Hub\n")?
  write_text(usb_devices / "1-1" / "idVendor", "1a40\n")?
  write_text(usb_devices / "1-1" / "idProduct", "0101\n")?
  write_text(usb_devices / "1-1.2" / "speed", "12\n")?
  write_text(usb_devices / "1-1.2" / "serial", "ABC123\n")?
  write_text(usb_devices / "1-1.2" / "version", "1.10\n")?
  let info = disk_linux.disk_info_from_sysfs("sdf", block_root, [], "", usb_devices)?
  assert info.transport_speed_mbps == 12.0
  assert info.transport_path == "usb1 / 1-1 USB 2.0 Hub (1a40:0101) / port 2"
  assert info.serial_number == "ABC123"
  assert info.transport_version == "1.10"
  let line = model.format_disk(info)?
  assert "USB 12 Mb/s" in line
}
