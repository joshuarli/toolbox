from __future__ import annotations

import subprocess
from pathlib import Path
from unittest.mock import patch

import pytest

from tool.disk import linux
from tool.disk.core import DiskError, DiskInfo, whole_disk_for_identifier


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
    _write(base / "sdb1" / "partition", "1\n")
    _write(base / "sdb2" / "partition", "2\n")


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
