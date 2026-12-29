from __future__ import annotations

import os
import subprocess
from pathlib import Path
from unittest.mock import patch

import pytest

from tool.disk import linux
from tool.disk.core import (
    DiskError,
    DiskInfo,
    format_disk,
    print_disk,
    whole_disk_for_identifier,
)


def test_automount_inhibited_leaves_own_marker_only_during_the_block(tmp_path: Path) -> None:
    inhibit_dir = tmp_path / "inhibit"
    other = inhibit_dir / "999999"
    _write(other, "")
    commands: list[list[str]] = []

    def run_privileged(argv: list[str]) -> int:
        commands.append(argv)
        return subprocess.run(argv, check=False).returncode

    with patch.object(linux, "AUTOMOUNT_INHIBIT_DIR", inhibit_dir), patch.object(
        linux, "run_privileged", run_privileged
    ):
        with linux.automount_inhibited("sdb", 26):
            marker = inhibit_dir / str(os.getpid())
            assert set(inhibit_dir.iterdir()) == {other, marker}
            assert marker.read_text() == "D:26\nN:sdb\n"
        assert set(inhibit_dir.iterdir()) == {other}
        with pytest.raises(RuntimeError, match="boom"), linux.automount_inhibited("sdb", 26):
            raise RuntimeError("boom")
        assert set(inhibit_dir.iterdir()) == {other}
    assert commands[0][:2] == ["mkdir", "-p"]


def _write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def _fake_usb_disk(block_root: Path) -> None:
    base = block_root / "sdb"
    _write(base / "size", "7913471\n")
    _write(base / "queue" / "logical_block_size", "512\n")
    _write(base / "queue" / "rotational", "1\n")
    _write(base / "removable", "1\n")
    _write(base / "ro", "0\n")
    _write(base / "diskseq", "26\n")
    _write(base / "device" / "vendor", "SanDisk \n")
    _write(base / "device" / "model", "Cruzer\n")
    _write(base / "queue" / "scheduler", "[mq-deadline] none\n")
    _write(base / "sdb1" / "partition", "1\n")
    _write(base / "sdb1" / "size", "5586912\n")
    _write(base / "sdb2" / "partition", "2\n")
    _write(base / "sdb2" / "size", "204800\n")


def test_usb_disk_description_from_sysfs(tmp_path: Path) -> None:
    block_root = tmp_path / "usb" / "block"
    _fake_usb_disk(block_root)
    mounts = [("/dev/sda3", "/"), ("/dev/sdb1", "/media/CLR_ISO")]
    data = linux.disk_info_from_sysfs("sdb", block_root, mounts=mounts, smart_status="")
    info = DiskInfo.from_plist(data)
    assert info.identifier == "sdb"
    assert info.device_node == "/dev/sdb"
    assert info.raw_node == "/dev/sdb"
    assert info.total_size == 7913471 * 512
    assert info.block_size == 512
    assert info.whole_disk is True
    assert info.writable is True
    assert info.internal is False
    assert info.ejectable is True
    assert info.removable_media_or_external is True
    assert info.is_removable_or_external is True
    assert info.mounted is True
    assert info.bus_protocol == "USB"
    assert info.media_name == "SanDisk Cruzer"
    assert info.solid_state is None
    assert info.io_scheduler == "mq-deadline"
    assert [(p.identifier, p.size, p.mountpoint) for p in info.partitions] == [
        ("sdb1", 5586912 * 512, "/media/CLR_ISO"),
        ("sdb2", 204800 * 512, ""),
    ]


def test_usb_link_speed_and_hub_path(tmp_path: Path) -> None:
    sys_root = tmp_path / "sys"
    usb_devices = tmp_path / "usb-devices"
    scsi_device = (
        sys_root
        / "devices/pci0000:00/0000:00:1a.7/usb1/1-1/1-1.2/1-1.2:1.0/host8/target8:0:0/8:0:0:0"
    )
    scsi_device.mkdir(parents=True)
    _write(scsi_device / "vendor", "USB\n")
    _write(scsi_device / "model", "Fash Disk\n")
    block_root = sys_root / "block"
    base = block_root / "sdf"
    base.mkdir(parents=True)
    (base / "device").symlink_to(scsi_device)
    _write(base / "size", "4096000\n")
    _write(base / "queue" / "logical_block_size", "512\n")
    _write(base / "queue" / "rotational", "1\n")
    _write(base / "removable", "1\n")
    _write(base / "ro", "0\n")
    _write(usb_devices / "1-1" / "product", "USB 2.0 Hub\n")
    _write(usb_devices / "1-1" / "idVendor", "1a40\n")
    _write(usb_devices / "1-1" / "idProduct", "0101\n")
    _write(usb_devices / "1-1.2" / "speed", "12\n")
    _write(usb_devices / "1-1.2" / "serial", "ABC123\n")
    _write(usb_devices / "1-1.2" / "version", "1.10\n")

    data = linux.disk_info_from_sysfs(
        "sdf", block_root, mounts=[], smart_status="", usb_devices=usb_devices
    )
    info = DiskInfo.from_plist(data)
    assert info.transport_speed_mbps == 12
    assert info.transport_path == "usb1 / 1-1 USB 2.0 Hub (1a40:0101) / port 2"
    assert info.serial_number == "ABC123"
    assert info.transport_version == "1.10"
    assert "USB 12 Mb/s" in format_disk(info)


def test_print_disk_shows_link_speed_and_bus_path(capsys: pytest.CaptureFixture[str]) -> None:
    info = DiskInfo.from_plist(
        {
            "DeviceIdentifier": "sdb",
            "DeviceNode": "/dev/sdb",
            "WholeDisk": True,
            "Writable": True,
            "WritableMedia": True,
            "BusProtocol": "USB",
            "TotalSize": 64_000_000_000,
            "DeviceBlockSize": 512,
            "TransportSpeedMbps": 480,
            "TransportPath": "usb1 / 1-1 USB 2.0 Hub (1a40:0101) / port 1",
            "SerialNumber": "ABC123",
            "TransportVersion": "2.00",
            "IOScheduler": "mq-deadline",
            "Partitions": [
                {
                    "DeviceIdentifier": "sdb1",
                    "Size": 2860498944,
                    "MountPoint": "/media/CLR_ISO",
                    "FilesystemType": "iso9660",
                }
            ],
        }
    )
    print_disk(info)
    out = capsys.readouterr().out
    assert "link speed: 480 Mb/s" in out
    assert "bus path:   usb1 / 1-1 USB 2.0 Hub (1a40:0101) / port 1" in out
    assert "usb version: 2.00" in out
    assert "serial:     ABC123" in out
    assert "io sched:   mq-deadline" in out
    assert "sdb1" in out
    assert "iso9660 mounted at /media/CLR_ISO" in out


def test_internal_sata_disk_is_not_erasable(tmp_path: Path) -> None:
    block_root = tmp_path / "block"
    base = block_root / "sda"
    _write(base / "size", "234441648\n")
    _write(base / "queue" / "logical_block_size", "512\n")
    _write(base / "queue" / "rotational", "0\n")
    _write(base / "removable", "0\n")
    _write(base / "ro", "0\n")
    _write(base / "device" / "model", "SSD2SC120G1CS175\n")
    _write(base / "device" / "vendor", "ATA\n")
    data = linux.disk_info_from_sysfs("sda", block_root, mounts=[("/dev/sda3", "/")], smart_status="Verified")
    info = DiskInfo.from_plist(data)
    assert info.internal is True
    assert info.solid_state is True
    assert info.is_removable_or_external is False
    assert info.smart_status == "Verified"


def test_partition_names_and_registry_identity(tmp_path: Path) -> None:
    block_root = tmp_path / "usb" / "block"
    _fake_usb_disk(block_root)
    assert linux.partition_names("sdb", block_root) == ["sdb1", "sdb2"]
    assert linux.registry_entry_id("sdb", block_root) == 26
    with pytest.raises(DiskError):
        linux.registry_entry_id("sdb1", block_root)


def test_root_backing_disks_from_mounts() -> None:
    assert linux.root_backing_disks("/dev/sda3 / xfs rw 0 0\n") == {"sda"}
    assert linux.root_backing_disks("/dev/nvme0n1p3 / ext4 rw 0 0\n") == {"nvme0n1"}
    assert linux.root_backing_disks("/dev/mapper/root / xfs rw 0 0\n") == set()
    assert linux.root_backing_disks("tmpfs /tmp tmpfs rw 0 0\n") == set()


def test_mounts_parsing_unescapes_octal() -> None:
    assert linux.parse_mounts("/dev/sdb1 /media/My\\040Disk iso9660 ro 0 0\n") == [
        ("/dev/sdb1", "/media/My Disk")
    ]


def test_whole_disk_for_linux_partitions() -> None:
    assert whole_disk_for_identifier("sdb1") == "sdb"
    assert whole_disk_for_identifier("nvme0n1p2") == "nvme0n1"
    assert whole_disk_for_identifier("mmcblk0p1") == "mmcblk0"
    assert whole_disk_for_identifier("disk7s1") == "disk7"


def test_physical_disk_names_excludes_loop_and_ram(tmp_path: Path) -> None:
    block_root = tmp_path / "block"
    for name in ("sda", "sdb", "nvme0n1", "loop0", "ram0", "mmcblk0", "mmcblk0boot0", "dm-0"):
        block_root.joinpath(name).mkdir(parents=True)
    assert linux.physical_disk_names(block_root) == ["mmcblk0", "nvme0n1", "sda", "sdb"]


def _completed(returncode: int) -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess(args=[], returncode=returncode, stdout="", stderr="")


def test_privilege_prefix_prefers_root_then_sudo_then_doas() -> None:
    with patch("tool.disk.linux.os.geteuid", return_value=0):
        assert linux._privilege_prefix() == []
    with (
        patch("tool.disk.linux.os.geteuid", return_value=1000),
        patch("tool.disk.linux.shutil.which", side_effect=lambda name: f"/usr/bin/{name}"),
        patch("tool.disk.linux.subprocess.run", return_value=_completed(0)),
    ):
        assert linux._privilege_prefix() == ["/usr/bin/sudo", "-n"]
    with (
        patch("tool.disk.linux.os.geteuid", return_value=1000),
        patch("tool.disk.linux.shutil.which", side_effect=lambda name: f"/usr/bin/{name}"),
        patch(
            "tool.disk.linux.subprocess.run",
            side_effect=[_completed(1), _completed(1), _completed(0)],
        ),
    ):
        assert linux._privilege_prefix() == ["/usr/bin/doas"]
    with (
        patch("tool.disk.linux.os.geteuid", return_value=1000),
        patch("tool.disk.linux.shutil.which", return_value=None),
        pytest.raises(DiskError, match="root privileges"),
    ):
        linux._privilege_prefix()


def test_sysfs_4kn_uses_512_byte_sector_counts(tmp_path: Path) -> None:
    _fake_usb_disk(tmp_path)
    base = tmp_path / "sdb"
    _write(base / "size", "8000000")
    _write(base / "queue" / "logical_block_size", "4096")
    _write(base / "sdb1" / "start", "2048")
    _write(base / "sdb2" / "start", "6000000")
    info = DiskInfo.from_plist(linux.disk_info_from_sysfs("sdb", tmp_path, mounts=[], smart_status=""))
    assert info.total_size == 8000000 * 512
    assert info.block_size == 4096
    assert info.partitions[0].size == 5586912 * 512
    assert linux.partition_ranges("sdb", tmp_path) == [(2048 * 512, 5586912 * 512), (6000000 * 512, 204800 * 512)]
