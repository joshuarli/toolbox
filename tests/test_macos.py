from __future__ import annotations

import contextlib
import errno
import os
import plistlib
import signal
import subprocess
import sys
import time
import unittest
from unittest.mock import MagicMock, patch

from tool.disk import macos
from tool.disk.errors import DiskError, UnsupportedPlatformError


class GateTests(unittest.TestCase):
    def test_is_macos_matches_sys_platform(self) -> None:
        with patch("tool.disk.macos.sys.platform", "darwin"):
            self.assertTrue(macos.is_macos())
        with patch("tool.disk.macos.sys.platform", "linux"):
            self.assertFalse(macos.is_macos())

    def test_require_macos_passes_on_darwin(self) -> None:
        with patch("tool.disk.macos.sys.platform", "darwin"):
            self.assertIsNone(macos.require_macos("test action"))

    def test_require_macos_fails_closed_elsewhere(self) -> None:
        with (
            patch("tool.disk.macos.sys.platform", "linux"),
            self.assertRaisesRegex(UnsupportedPlatformError, "macOS"),
        ):
            macos.require_macos("test action")

    def test_unsupported_platform_is_disk_error(self) -> None:
        self.assertTrue(issubclass(UnsupportedPlatformError, DiskError))

    def test_helpers_fail_closed_off_darwin(self) -> None:
        with patch("tool.disk.macos.sys.platform", "linux"):
            self.assertRaises(UnsupportedPlatformError, macos.plist_command, ["diskutil"])
            self.assertRaises(UnsupportedPlatformError, macos.disk_info_plist, "disk7")
            self.assertRaises(UnsupportedPlatformError, macos.physical_list_plist)
            self.assertRaises(UnsupportedPlatformError, macos.root_info_plist)
            self.assertRaises(UnsupportedPlatformError, macos.apfs_list_plist)
            self.assertRaises(UnsupportedPlatformError, macos.validate_sudo)
            self.assertRaises(UnsupportedPlatformError, macos.sudo_prefix)
            self.assertRaises(UnsupportedPlatformError, macos.unmount_disk, "/dev/disk7")
            self.assertRaises(UnsupportedPlatformError, macos.start_caffeinate)
            self.assertRaises(UnsupportedPlatformError, macos.disk_list_plist)
            self.assertRaises(UnsupportedPlatformError, macos.registry_entry_id, "disk7")
            self.assertRaises(UnsupportedPlatformError, macos.run_privileged, ["fio"])
            self.assertRaises(UnsupportedPlatformError, macos.flush_device_cache, "/dev/rdisk7")


class RegistryIdentityTests(unittest.TestCase):
    def lookup(self, entries: object) -> int:
        process = MagicMock(stdout=plistlib.dumps(entries))
        with (
            patch("tool.disk.macos.sys.platform", "darwin"),
            patch("tool.disk.macos.subprocess.run", return_value=process),
        ):
            return macos.registry_entry_id("disk7")

    def test_selects_the_whole_disk(self) -> None:
        entries = [
            {"BSD Name": "disk7", "Whole": True, "IORegistryEntryID": 70},
            {"BSD Name": "disk7s1", "Whole": False, "IORegistryEntryID": 71},
        ]
        self.assertEqual(self.lookup(entries), 70)

    def test_missing_or_ambiguous_identity_fails_closed(self) -> None:
        entry = {"BSD Name": "disk7", "Whole": True, "IORegistryEntryID": 70}
        for entries in ([], {}, [entry, entry], [{"BSD Name": "disk7", "Whole": True}]):
            with self.assertRaises(DiskError):
                self.lookup(entries)


class FlushTests(unittest.TestCase):
    def flush(self, returncode: int) -> bool:
        with (
            patch("tool.disk.macos.sys.platform", "darwin"),
            patch("tool.disk.macos.run_privileged", return_value=returncode),
        ):
            return macos.flush_device_cache("/dev/rdisk7")

    def test_distinguishes_unsupported_from_failed(self) -> None:
        self.assertTrue(self.flush(0))
        self.assertFalse(self.flush(errno.ENOTTY))
        with self.assertRaises(DiskError):
            self.flush(errno.EIO)


def test_privileged_commands_run_under_sudo():
    process = MagicMock()
    process.wait.return_value = 3
    with (
        patch("tool.disk.macos.sys.platform", "darwin"),
        patch("tool.disk.macos.validate_sudo") as validate_sudo,
        patch("tool.disk.macos.subprocess.Popen", return_value=process) as popen,
    ):
        assert macos.run_privileged(["fio", "--version"]) == 3
    validate_sudo.assert_called_once_with()
    popen.assert_called_once_with(["/usr/bin/sudo", "-n", "fio", "--version"])


def test_interrupt_waits_for_the_privileged_child_to_exit(tmp_path):
    ready, finished = tmp_path / "ready", tmp_path / "finished"
    child = f"trap 'sleep 1; : > {finished}; exit 0' INT; : > {ready}; while :; do sleep 0.05; done"
    parent = f"""
from unittest.mock import patch
from tool.disk import macos
with (
    patch.object(macos, "require_macos"),
    patch.object(macos, "validate_sudo"),
    patch.object(macos, "sudo_prefix", return_value=[]),
):
    try:
        macos.run_privileged(["/bin/sh", "-c", {child!r}])
    except KeyboardInterrupt:
        raise SystemExit(130)
"""
    process = subprocess.Popen([sys.executable, "-c", parent], start_new_session=True)
    try:
        deadline = time.monotonic() + 30
        while not ready.exists():
            assert time.monotonic() < deadline
            time.sleep(0.02)
        os.killpg(process.pid, signal.SIGINT)
        assert process.wait(timeout=30) == 130
        assert finished.exists()
    finally:
        with contextlib.suppress(ProcessLookupError):
            os.killpg(process.pid, signal.SIGKILL)
        process.wait()


if __name__ == "__main__":
    unittest.main()


def test_partition_ranges_only_include_direct_slices() -> None:
    entries = [{"BSD Name": name, "Base": 4096, "Size": 8192} for name in ("disk4s1", "disk4s1s2", "disk40s1")]
    with patch.object(macos, "_load_plist", return_value=entries):
        assert macos.partition_ranges("disk4") == [(4096, 8192)]
