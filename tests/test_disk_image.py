"""Run disk commands with real fio against an attached macOS disk image.

The image is a real block device with a raw node, so geometry, flushing, I/O
Registry identity and fio's device handling are exercised. ``diskutil`` reports
it as virtual; tests add it to the physical-disk list and drop sudo, which its
owner does not need. Nothing here qualifies USB bridges, SMART or performance.
"""

from __future__ import annotations

import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from unittest.mock import patch

import pytest

from tool import cli
from tool.disk import core as disk
from tool.disk import macos, preflight

IMAGE_BYTES = 8 * disk.MIB + 3 * 512
STALE = b"\xaa"


@pytest.fixture(scope="module", autouse=True)
def _requirements():
    if sys.platform != "darwin":
        pytest.skip("disk images need macOS")
    try:
        preflight.run_preflight()
    except preflight.PreflightError as exc:
        pytest.skip(str(exc))


def _attach(image: Path, *options: str) -> str:
    result = subprocess.run(
        [macos.DISKUTIL, "image", "attach", *options, str(image)], capture_output=True, text=True, check=True
    )
    match = re.search(r"/dev/(disk\d+)\b", result.stdout)
    assert match is not None, result.stdout
    identifier = match.group(1)
    info = plistlib.loads(
        subprocess.run([macos.DISKUTIL, "info", "-plist", identifier], capture_output=True, check=True).stdout
    )
    assert info["VirtualOrPhysical"] == "Virtual"
    assert info["BusProtocol"] == "Disk Image"
    return identifier


def _eject(identifier: str) -> None:
    subprocess.run([macos.DISKUTIL, "eject", identifier], capture_output=True, check=True)


@pytest.fixture
def image(tmp_path):
    path = tmp_path / "disk.img"
    path.write_bytes(STALE * IMAGE_BYTES)
    return path


@pytest.fixture
def attached(image):
    identifier = _attach(image, "--noMount")
    yield identifier
    _eject(identifier)


def _run(identifier: str, *argv: str) -> int:
    physical = disk.physical_disks()
    with (
        patch("tool.disk.core.physical_disks", return_value=physical | {identifier}),
        patch("tool.disk.macos.validate_sudo"),
        patch("tool.disk.macos.sudo_prefix", return_value=[]),
        patch("tool.disk.macos.unmount_disk"),
        patch.object(disk.confirm_target, "__kwdefaults__", {"input_fn": lambda prompt: prompt.split("'")[1]}),
    ):
        return cli.main(["disk", *argv, identifier])


def _write_raw(identifier: str, offset: int, data: bytes) -> None:
    with open(f"/dev/r{identifier}", "r+b", buffering=0) as device:
        device.seek(offset)
        device.write(data)


def test_qualify_overwrites_every_sector_and_verify_only_finds_each_bad_block(attached, image, tmp_path):
    report_path = tmp_path / "qualify.json"
    assert _run(attached, "qualify", "--seconds", "1", "--report", str(report_path)) == 0

    report = json.loads(report_path.read_text())
    assert report["passed"] is True
    results = {result["name"]: result for result in report["results"]}
    assert results["full-integrity"]["report"]["write"]["bytes"] == 8 * disk.MIB
    assert results["full-integrity-tail"]["report"]["write"]["bytes"] == 3 * 512
    assert results["flush-device-cache"]["note"] is None
    content = image.read_bytes()
    assert all(content[start : start + 512] != STALE * 512 for start in range(0, IMAGE_BYTES, 512))

    assert _run(attached, "qualify", "--verify-only") == 0

    _write_raw(attached, 2 * disk.MIB, bytes(512))
    _write_raw(attached, 6 * disk.MIB, bytes(512))
    _write_raw(attached, IMAGE_BYTES - 512, bytes(512))
    damaged = tmp_path / "damaged.json"
    assert _run(attached, "qualify", "--verify-only", "--report", str(damaged)) == 1
    assert [result["report"]["errors"] for result in json.loads(damaged.read_text())["results"]] == [2, 1]


def test_scan_and_bench_read_the_device_without_changing_it(attached, image, tmp_path):
    before = image.read_bytes()
    report_path = tmp_path / "scan.json"
    assert _run(attached, "scan", "--report", str(report_path)) == 0
    assert _run(attached, "bench", "--seconds", "1") == 0
    assert image.read_bytes() == before
    results = json.loads(report_path.read_text())["results"]
    assert sum(result["report"]["read"]["bytes"] for result in results) == IMAGE_BYTES


def test_virtual_disk_is_refused_without_the_test_override(attached, image, capsys):
    before = image.read_bytes()
    assert cli.main(["disk", "qualify", attached]) == 2
    assert "not a physical whole disk" in capsys.readouterr().err
    assert image.read_bytes() == before


def test_reattaching_the_same_image_changes_its_identity(image):
    identities = set()
    for _ in range(2):
        identifier = _attach(image, "--noMount")
        try:
            identities.add(macos.registry_entry_id(identifier))
        finally:
            _eject(identifier)
    assert len(identities) == 2


def test_mounted_apfs_volume_is_traced_to_its_disk(tmp_path):
    path = tmp_path / "apfs.dmg"
    subprocess.run(
        ["/usr/bin/hdiutil", "create", "-quiet", "-size", "40m", "-fs", "APFS", "-volname", "TOOLTEST", str(path)],
        check=True,
    )
    identifier = _attach(path, "--nobrowse", "--mountPoint", str(tmp_path / "mount"))
    try:
        assert disk.mounted_volumes(identifier)
    finally:
        _eject(identifier)
