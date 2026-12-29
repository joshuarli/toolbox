from __future__ import annotations

import contextlib
import io
import itertools
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, call, patch

import pytest

from tool import cli
from tool.disk import core as disk
from tool.disk import preflight


def _preflight_info() -> preflight.PreflightInfo:
    return preflight.PreflightInfo(
        platform="macOS 26.5.2",
        fio_path="/opt/homebrew/bin/fio",
        fio_version="fio-3.42",
    )


class NormalizeDiskTests(unittest.TestCase):
    def test_accepts_whole_disk_forms(self) -> None:
        self.assertEqual(disk.normalize_disk("disk7"), "disk7")
        self.assertEqual(disk.normalize_disk("/dev/disk7"), "disk7")
        self.assertEqual(disk.normalize_disk("sdb"), "sdb")
        self.assertEqual(disk.normalize_disk("/dev/sdb"), "sdb")
        self.assertEqual(disk.normalize_disk("nvme0n1"), "nvme0n1")
        self.assertEqual(disk.normalize_disk("/dev/mmcblk0"), "mmcblk0")

    def test_rejects_partition(self) -> None:
        with self.assertRaisesRegex(ValueError, "whole disk"):
            disk.normalize_disk("/dev/disk7s1")
        with self.assertRaisesRegex(ValueError, "whole disk"):
            disk.normalize_disk("/dev/sdb1")
        with self.assertRaisesRegex(ValueError, "whole disk"):
            disk.normalize_disk("nvme0n1p1")

    def test_rejects_raw_path(self) -> None:
        with self.assertRaisesRegex(ValueError, "diskN"):
            disk.normalize_disk("/dev/rdisk7")


class DiskInfoTests(unittest.TestCase):
    def test_parses_safe_removable_disk(self) -> None:
        info = disk.DiskInfo.from_plist(
            {
                "DeviceIdentifier": "disk7",
                "DeviceNode": "/dev/disk7",
                "WholeDisk": True,
                "Writable": True,
                "WritableMedia": True,
                "Internal": True,
                "Ejectable": True,
                "Removable": True,
                "RemovableMedia": True,
                "RemovableMediaOrExternalDevice": True,
                "BusProtocol": "Secure Digital",
                "MediaName": "SD Card Reader Media",
                "MediaType": "Generic",
                "TotalSize": 64_000_000_000,
                "DeviceBlockSize": 512,
            }
        )
        self.assertEqual(info.identifier, "disk7")
        self.assertTrue(info.is_removable_or_external)
        self.assertEqual(info.raw_node, "/dev/rdisk7")

    def test_rejects_missing_identifier(self) -> None:
        with self.assertRaisesRegex(ValueError, "DeviceIdentifier"):
            disk.DiskInfo.from_plist({"WholeDisk": True})


def _plist_dict(identifier: str = "disk7", **overrides: object) -> dict[str, object]:
    values: dict[str, object] = {
        "DeviceIdentifier": identifier,
        "DeviceNode": f"/dev/{identifier}",
        "WholeDisk": True,
        "Writable": True,
        "WritableMedia": True,
        "Internal": False,
        "Ejectable": True,
        "Removable": True,
        "RemovableMedia": True,
        "RemovableMediaOrExternalDevice": True,
        "BusProtocol": "USB",
        "MediaName": "Reader Media",
        "MediaType": "Generic",
        "TotalSize": 64_000_000_000,
        "DeviceBlockSize": 512,
    }
    values.update(overrides)
    return values


class SafetyTests(unittest.TestCase):
    def make_info(self, **overrides: object) -> disk.DiskInfo:
        values = _plist_dict("disk7")
        values.update(overrides)
        return disk.DiskInfo.from_plist(values)

    def test_safe_physical_removable_disk_passes(self) -> None:
        disk.validate_erasable(self.make_info(), {"disk7"}, set())

    def test_external_fixed_media_is_allowed(self) -> None:
        info = self.make_info(
            Internal=False,
            Ejectable=False,
            Removable=False,
            RemovableMedia=False,
            RemovableMediaOrExternalDevice=False,
        )
        disk.validate_erasable(info, {"disk7"}, set())

    def test_internal_nonremovable_disk_is_refused(self) -> None:
        info = self.make_info(
            Internal=True,
            Ejectable=False,
            Removable=False,
            RemovableMedia=False,
            RemovableMediaOrExternalDevice=False,
        )
        with self.assertRaisesRegex(disk.SafetyError, "removable/external"):
            disk.validate_erasable(info, {"disk7"}, set())

    def test_nonphysical_disk_is_refused(self) -> None:
        with self.assertRaisesRegex(disk.SafetyError, "physical"):
            disk.validate_erasable(self.make_info(), {"disk0"}, set())

    def test_partition_like_plist_is_refused(self) -> None:
        with self.assertRaisesRegex(disk.SafetyError, "whole disk"):
            disk.validate_erasable(self.make_info(WholeDisk=False), {"disk7"}, set())

    def test_read_only_disk_is_refused(self) -> None:
        with self.assertRaisesRegex(disk.SafetyError, "writable"):
            disk.validate_erasable(self.make_info(Writable=False), {"disk7"}, set())

    def test_root_backing_disk_is_refused(self) -> None:
        with self.assertRaisesRegex(disk.SafetyError, "running system"):
            disk.validate_erasable(self.make_info(), {"disk7"}, {"disk7"})


class EligibilityEvidenceTests(unittest.TestCase):
    def make_info(self, **overrides: object) -> disk.DiskInfo:
        return disk.DiskInfo.from_plist(_plist_dict("disk7", **overrides))

    def test_missing_internal_is_refused(self) -> None:
        values = _plist_dict("disk7")
        del values["Internal"]
        for flag in ("Ejectable", "Removable", "RemovableMedia", "RemovableMediaOrExternalDevice"):
            values[flag] = False
        with self.assertRaisesRegex(disk.SafetyError, "removable/external"):
            disk.validate_erasable(disk.DiskInfo.from_plist(values), {"disk7"}, set())

    def test_malformed_internal_is_refused(self) -> None:
        for malformed in ("yes", 1, None, [], {}):
            info = self.make_info(
                Internal=malformed,
                Ejectable=False,
                Removable=False,
                RemovableMedia=False,
                RemovableMediaOrExternalDevice=False,
            )
            with self.assertRaisesRegex(disk.SafetyError, "removable/external"):
                disk.validate_erasable(info, {"disk7"}, set())

    def test_explicit_external_media_is_accepted(self) -> None:
        info = self.make_info(
            Internal=False,
            Ejectable=False,
            Removable=False,
            RemovableMedia=False,
            RemovableMediaOrExternalDevice=False,
        )
        disk.validate_erasable(info, {"disk7"}, set())

    def test_builtin_removable_reader_is_accepted(self) -> None:
        info = self.make_info(
            Internal=True,
            Ejectable=False,
            Removable=True,
            RemovableMedia=False,
            RemovableMediaOrExternalDevice=False,
        )
        disk.validate_erasable(info, {"disk7"}, set())

    def test_malformed_removable_evidence_does_not_grant_access(self) -> None:
        info = self.make_info(
            Internal=True,
            Ejectable="yes",
            Removable=None,
            RemovableMedia=1,
            RemovableMediaOrExternalDevice={},
        )
        with self.assertRaisesRegex(disk.SafetyError, "removable/external"):
            disk.validate_erasable(info, {"disk7"}, set())


class RootBackingDiskTests(unittest.TestCase):
    def test_resolves_apfs_root_to_physical_whole_disk(self) -> None:
        root = {
            "DeviceIdentifier": "disk9s1s1",
            "ParentWholeDisk": "disk9",
            "APFSContainerReference": "disk9",
        }
        apfs = {
            "Containers": [
                {
                    "ContainerReference": "disk9",
                    "PhysicalStores": [{"DeviceIdentifier": "disk7s2", "Size": 1_000_000}],
                    "Volumes": [{"DeviceIdentifier": "disk9s1"}],
                }
            ]
        }
        self.assertEqual(
            disk.root_backing_disks_from_plists(root, apfs),
            {"disk7"},
        )

    def test_non_apfs_root_uses_parent_whole_disk(self) -> None:
        root = {"DeviceIdentifier": "disk5s2", "ParentWholeDisk": "disk5"}
        self.assertEqual(
            disk.root_backing_disks_from_plists(root, None),
            {"disk5"},
        )

    def test_apfs_root_without_physical_stores_fails_closed(self) -> None:
        root = {
            "DeviceIdentifier": "disk9s1",
            "APFSContainerReference": "disk9",
        }
        apfs = {
            "Containers": [
                {
                    "ContainerReference": "disk9",
                    "PhysicalStores": [],
                    "Volumes": [{"DeviceIdentifier": "disk9s1"}],
                }
            ]
        }
        self.assertEqual(disk.root_backing_disks_from_plists(root, apfs), set())

    def _apfs_with_stores(self, stores: list[object]) -> tuple[dict[str, object], dict[str, object]]:
        root: dict[str, object] = {
            "DeviceIdentifier": "disk9s1",
            "APFSContainerReference": "disk9",
        }
        apfs: dict[str, object] = {
            "Containers": [
                {
                    "ContainerReference": "disk9",
                    "PhysicalStores": stores,
                    "Volumes": [{"DeviceIdentifier": "disk9s1"}],
                }
            ]
        }
        return root, apfs

    def test_apfs_partial_store_mapping_fails_closed(self) -> None:
        root, apfs = self._apfs_with_stores(
            [{"DeviceIdentifier": "disk0s2"}, {"DeviceIdentifier": None}]
        )
        self.assertEqual(disk.root_backing_disks_from_plists(root, apfs), set())

    def test_apfs_malformed_store_identifier_fails_closed(self) -> None:
        for malformed in ("", "not-a-disk", "disk0p2", 42, {"DeviceIdentifier": "disk0"}):
            root, apfs = self._apfs_with_stores(
                [{"DeviceIdentifier": "disk0s2"}, {"DeviceIdentifier": malformed}]
            )
            self.assertEqual(disk.root_backing_disks_from_plists(root, apfs), set())

    def test_apfs_non_mapping_store_entry_fails_closed(self) -> None:
        root, apfs = self._apfs_with_stores([{"DeviceIdentifier": "disk0s2"}, "disk5s2"])
        self.assertEqual(disk.root_backing_disks_from_plists(root, apfs), set())

    def test_apfs_all_mappable_stores_resolve(self) -> None:
        root, apfs = self._apfs_with_stores(
            [{"DeviceIdentifier": "disk0s2"}, {"DeviceIdentifier": "disk5s2"}]
        )
        self.assertEqual(disk.root_backing_disks_from_plists(root, apfs), {"disk0", "disk5"})


class ConfirmationTests(unittest.TestCase):
    def test_normal_mode_requires_exact_erase_token(self) -> None:
        seen: list[str] = []
        disk.confirm_target(
            "disk7",
            verify_only=False,
            input_fn=lambda prompt: seen.append(prompt) or "ERASE disk7",
        )
        self.assertIn("ERASE disk7", seen[0])

    def test_verify_mode_requires_exact_verify_token(self) -> None:
        disk.confirm_target(
            "disk7",
            verify_only=True,
            input_fn=lambda prompt: "VERIFY disk7",
        )

    def test_confirmation_mismatch_is_error(self) -> None:
        with self.assertRaisesRegex(disk.DiskError, "confirmation"):
            disk.confirm_target(
                "disk7",
                verify_only=False,
                input_fn=lambda prompt: "no",
            )


@pytest.mark.parametrize("field", ["TotalSize", "DeviceBlockSize"])
@pytest.mark.parametrize("value", [-1, 0, 511])
def test_impossible_geometry_is_refused(field, value):
    info = disk.DiskInfo.from_plist(_plist_dict(**{field: value}))
    with pytest.raises(disk.SafetyError, match="invalid geometry"):
        disk.validate_readable(info, {"disk7"})


@pytest.mark.parametrize("field", ["Writable", "WritableMedia"])
def test_missing_writability_evidence_is_refused(field):
    plist = _plist_dict()
    del plist[field]
    with pytest.raises(disk.SafetyError, match="not writable"):
        disk.validate_erasable(disk.DiskInfo.from_plist(plist), {"disk7"}, set())


def test_internal_system_disk_is_readable_but_not_erasable():
    info = disk.DiskInfo.from_plist(
        _plist_dict(
            "disk0",
            Internal=True,
            Ejectable=False,
            Removable=False,
            RemovableMedia=False,
            RemovableMediaOrExternalDevice=False,
        )
    )
    disk.validate_readable(info, {"disk0"})
    with pytest.raises(disk.SafetyError):
        disk.validate_erasable(info, {"disk0"}, {"disk0"})


@pytest.mark.parametrize("size", [64_000_000_000, 1_000_204_886_016, 16 * disk.MIB, 1536])
def test_extents_cover_every_byte_once(size):
    info = disk.DiskInfo.from_plist(_plist_dict(TotalSize=size))
    position = 0
    for _suffix, extent in disk.full_capacity_extents(info):
        assert extent.offset == position
        assert extent.size % extent.block_size == 0
        position += extent.size
    assert position == size


def test_sampled_extents_cover_about_two_percent_in_regions():
    info = disk.DiskInfo.from_plist(_plist_dict(TotalSize=100 * 1024**3))
    extents = disk.sampled_extents(info)
    assert len(extents) == 20
    covered = sum(extent.size for _suffix, extent in extents)
    assert 0.01 < covered / info.total_size < 0.03
    starts = [extent.offset for _suffix, extent in extents]
    assert starts == sorted(starts)
    for (_left_suffix, left), (_right_suffix, right) in itertools.pairwise(extents):
        assert left.offset + left.size <= right.offset
    last = extents[-1][1]
    assert last.offset + last.size <= info.total_size
    assert info.total_size - (last.offset + last.size) < disk.MIB


def test_sampled_extents_fall_back_to_full_for_small_disks():
    info = disk.DiskInfo.from_plist(_plist_dict(TotalSize=256 * disk.MIB))
    assert disk.sampled_extents(info) == disk.full_capacity_extents(info)


def test_sampled_integrity_tests_are_named_and_verify():
    info = disk.DiskInfo.from_plist(_plist_dict(TotalSize=100 * 1024**3))
    tests = disk.integrity_tests(info, sampled=True)
    assert len(tests) == 20
    assert tests[0].name == "sampled-integrity-sample1"
    assert all(test.verification is disk.Verification.WRITE_THEN_READ for test in tests)


def test_each_qualification_writes_a_different_seed():
    info = disk.DiskInfo.from_plist(_plist_dict())
    seeds = {test.seed for _ in range(8) for test in disk.integrity_tests(info)}
    assert len(seeds) == 8


def test_read_only_workloads_cannot_write():
    info = disk.DiskInfo.from_plist(_plist_dict(TotalSize=1_000_204_886_016))
    for test in [*disk.scan_tests(info), *disk.read_benchmarks(30)]:
        argv = test.argv("fio", "/dev/rdisk7", Path("report"))
        assert "--readonly" in argv
        assert {"--rw=read", "--rw=randread"} & set(argv)


class PromptTests(unittest.TestCase):
    def choose(self, *answers: str) -> disk.DiskInfo:
        disks = [disk.DiskInfo.from_plist(_plist_dict(name)) for name in ("disk4", "disk6")]
        remaining = iter(answers)
        return disk.prompt_for_disk(
            disks, input_fn=lambda _prompt: next(remaining), output_fn=lambda _line: None
        )

    def test_selects_numbered_choice(self) -> None:
        self.assertEqual(self.choose("2").identifier, "disk6")

    def test_reprompts_after_invalid_then_selects(self) -> None:
        self.assertEqual(self.choose("0", "3", "bogus", "1").identifier, "disk4")

    def test_quit_is_cancelled(self) -> None:
        with self.assertRaisesRegex(disk.DiskError, "cancelled"):
            self.choose("q")

    def test_no_disks_is_error(self) -> None:
        with self.assertRaisesRegex(disk.DiskError, "no suitable"):
            disk.prompt_for_disk([])

    def test_eof_is_error(self) -> None:
        with self.assertRaisesRegex(disk.DiskError, "no disk selected"):
            disk.prompt_for_disk(
                [disk.DiskInfo.from_plist(_plist_dict())],
                input_fn=MagicMock(side_effect=EOFError),
                output_fn=lambda _line: None,
            )


def _fio_stats(size: int = 0) -> dict[str, object]:
    return {
        "io_bytes": size,
        "bw_bytes": size,
        "iops": 1.5,
        "clat_ns": {"percentile": {"50.000000": 1000, "99.000000": 2000, "99.900000": 3000}},
    }


def _fio_json(*, read: int = 0, write: int = 0, error: int = 0, **job: object) -> str:
    return json.dumps(
        {"jobs": [{"error": error, "read": _fio_stats(read), "write": _fio_stats(write), **job}]}, indent=2
    )


def test_fio_report_is_found_after_error_messages():
    report = disk.parse_fio_report("verify: bad magic header {\n" + _fio_json(read=4096, total_err=2))
    assert report.errors == 2
    assert report.read == disk.IoStats(4096, 4096, 1.5, 1000, 2000, 3000)


@pytest.mark.parametrize("text", ["", "fio: failed", "{", "{}", '{"jobs": []}', '{"jobs": [{"error": 0}]}'])
def test_unusable_fio_report_is_an_error(text):
    with pytest.raises(disk.DiskError):
        disk.parse_fio_report(text)


def test_errors_and_missing_coverage_fail_even_when_fio_exits_zero():
    info = disk.DiskInfo.from_plist(_plist_dict(TotalSize=disk.MIB))
    scan, write = disk.scan_tests(info)[0], disk.integrity_tests(info)[0]

    def failure(test: disk.FioTest, **values: int) -> str | None:
        return disk.workload_failure(test, 0, disk.parse_fio_report(_fio_json(**values)))

    assert failure(scan, read=disk.MIB, total_err=0) is None
    assert failure(scan, read=disk.MIB, total_err=1) is not None
    assert failure(scan, read=disk.MIB - 512) is not None
    assert failure(write, read=disk.MIB, write=disk.MIB) is None
    assert failure(write, read=disk.MIB, write=disk.MIB - 512) is not None


class FakeMacOS:
    """Stand-in for ``tool.disk.macos`` whose disk can be swapped or remounted mid-run."""

    def __init__(self, identifiers: tuple[str, ...] = ("disk7",)) -> None:
        self.plists = {
            "disk0": _plist_dict(
                "disk0",
                Internal=True,
                Ejectable=False,
                Removable=False,
                RemovableMedia=False,
                RemovableMediaOrExternalDevice=False,
            ),
            **{
                identifier: _plist_dict(identifier, Mounted=False, TotalSize=2 * disk.MIB + 512)
                for identifier in identifiers
            },
        }
        self.plist = self.plists[identifiers[0]]
        self.registry_entry_id = 100
        self.disk_list: object = [{"DeviceIdentifier": identifier, "Partitions": []} for identifier in identifiers]
        self.launches: list[list[str]] = []
        self.macos = MagicMock()
        self.macos.physical_list_plist.return_value = {"WholeDisks": ["disk0", *identifiers]}
        self.macos.root_info_plist.return_value = {"DeviceIdentifier": "disk0s1", "ParentWholeDisk": "disk0"}
        self.macos.disk_info_plist.side_effect = lambda target: dict(self.plists[target])
        self.macos.registry_entry_id.side_effect = lambda _target: self.registry_entry_id
        self.macos.disk_list_plist.side_effect = lambda: {"AllDisksAndPartitions": self.disk_list}
        self.macos.flush_device_cache.return_value = True
        self.macos.root_backing_disks.return_value = {"disk0"}
        self.macos.is_raw_device.return_value = True

    def swap(self) -> None:
        """Replace the disk with one that has identical descriptive properties."""
        self.registry_entry_id += 1

    def mount_partition(self) -> None:
        self.disk_list = [
            {
                "DeviceIdentifier": "disk7",
                "Partitions": [{"DeviceIdentifier": "disk7s1", "MountPoint": "/Volumes/CARD"}],
            }
        ]

    def mount_apfs_volume(self) -> None:
        self.disk_list = [
            {"DeviceIdentifier": "disk7", "Partitions": [{"DeviceIdentifier": "disk7s1"}]},
            {
                "DeviceIdentifier": "disk8",
                "APFSPhysicalStores": [{"DeviceIdentifier": "disk7s1"}],
                "APFSVolumes": [{"DeviceIdentifier": "disk8s1", "MountPoint": "/Volumes/CARD"}],
            },
        ]


class OrchestrationTests(unittest.TestCase):
    """Drive commands through the CLI; no device, privilege prompt or fio process is touched."""

    def drive(self, fake: FakeMacOS, *argv: str, fail_at=None, after_launch=None, on_confirm=None) -> int:
        def _fio(command: list[str]) -> int:
            index = len(fake.launches)
            fake.launches.append(command)
            options = dict(arg.split("=", 1) for arg in command if "=" in arg)
            size = int(options.get("--size", 4096))
            Path(options["--output"]).write_text(_fio_json(read=size, write=size))
            if after_launch is not None and index == 0:
                after_launch()
            return int(index == fail_at)

        def _input(prompt: str) -> str:
            if on_confirm is not None:
                on_confirm()
            return prompt.split("'")[1]

        fake.macos.run_privileged.side_effect = _fio
        self.stderr = io.StringIO()
        with (
            patch("tool.disk.core.backend", fake.macos),
            patch("tool.disk.core.preflight.run_preflight", return_value=_preflight_info()),
            patch.object(disk.confirm_target, "__kwdefaults__", {"input_fn": _input}),
            contextlib.redirect_stdout(io.StringIO()),
            contextlib.redirect_stderr(self.stderr),
        ):
            return cli.main(["disk", *argv])

    def test_qualify_covers_the_disk_then_flushes(self) -> None:
        fake = FakeMacOS()
        self.assertEqual(self.drive(fake, "qualify", "disk7"), 0)
        self.assertEqual(len(fake.launches), 7)
        for command in fake.launches:
            self.assertIn("--filename=/dev/rdisk7", command)
        fake.macos.unmount_disk.assert_called_once_with("/dev/disk7")
        fake.macos.flush_device_cache.assert_called_once_with("/dev/rdisk7")
        fake.macos.automount_inhibited.assert_called_once_with("disk7", 100)
        names = [str(call_) for call_ in fake.macos.mock_calls]
        assert names.index("call.automount_inhibited('disk7', 100)") < names.index("call.unmount_disk('/dev/disk7')")

    def test_qualify_multiple_disks_in_one_call(self) -> None:
        fake = FakeMacOS(("disk7", "disk8"))
        self.assertEqual(self.drive(fake, "qualify", "disk7", "disk8"), 0)
        self.assertEqual(len(fake.launches), 14)
        self.assertEqual(
            fake.macos.unmount_disk.call_args_list,
            [call("/dev/disk7"), call("/dev/disk8")],
        )
        self.assertEqual(fake.macos.flush_device_cache.call_count, 2)

    def test_multi_disk_scan_continues_after_a_disk_fails(self) -> None:
        fake = FakeMacOS(("disk7", "disk8"))
        self.assertEqual(self.drive(fake, "scan", "disk7", "disk8", fail_at=0), 1)
        self.assertEqual(len(fake.launches), 4)

    def test_duplicate_disk_is_refused_before_any_work(self) -> None:
        fake = FakeMacOS()
        self.assertEqual(self.drive(fake, "scan", "disk7", "disk7"), 2)
        self.assertEqual(fake.launches, [])

    def test_ineligible_later_disk_blocks_the_whole_qualify(self) -> None:
        fake = FakeMacOS()
        self.assertEqual(self.drive(fake, "qualify", "disk7", "disk0"), 2)
        self.assertEqual(fake.launches, [])
        fake.macos.unmount_disk.assert_not_called()

    def test_report_covers_multiple_disks(self) -> None:
        fake = FakeMacOS(("disk7", "disk8"))
        with tempfile.TemporaryDirectory() as scratch:
            report = Path(scratch) / "report.json"
            self.assertEqual(self.drive(fake, "scan", "--report", str(report), "disk7", "disk8"), 0)
            document = json.loads(report.read_text())
        self.assertTrue(document["passed"])
        self.assertEqual([entry["disk"]["identifier"] for entry in document["disks"]], ["disk7", "disk8"])

    def test_unmount_flag_unmounts_before_a_read_only_suite(self) -> None:
        fake = FakeMacOS()
        fake.mount_partition()
        fake.macos.unmount_disk.side_effect = lambda _node: setattr(
            fake, "disk_list", [{"DeviceIdentifier": "disk7", "Partitions": []}]
        )
        self.assertEqual(self.drive(fake, "bench", "--unmount", "disk7"), 0)
        fake.macos.unmount_disk.assert_called_once_with("/dev/disk7")
        fake.macos.automount_inhibited.assert_called_once_with("disk7", 100)
        self.assertTrue(fake.launches)
        for launch in fake.launches:
            self.assertIn("--readonly", launch)

    def test_sampled_qualify_passes(self) -> None:
        fake = FakeMacOS()
        self.assertEqual(self.drive(fake, "qualify", "--sampled", "disk7"), 0)

    def test_verify_only_never_writes(self) -> None:
        fake = FakeMacOS()
        self.assertEqual(self.drive(fake, "qualify", "--verify-only", "disk7"), 0)
        self.assertEqual(len(fake.launches), 2)
        for command in fake.launches:
            self.assertIn("--verify_only=1", command)
        fake.macos.flush_device_cache.assert_not_called()

    def test_scan_and_bench_leave_the_disk_mounted_and_read_only(self) -> None:
        for command in ("scan", "bench"):
            fake = FakeMacOS()
            fake.mount_partition()
            self.assertEqual(self.drive(fake, command, "disk7"), 0)
            self.assertTrue(fake.launches)
            for launch in fake.launches:
                self.assertIn("--readonly", launch)
            fake.macos.unmount_disk.assert_not_called()

    def test_identical_disk_swapped_during_confirmation_is_not_unmounted(self) -> None:
        fake = FakeMacOS()
        self.assertEqual(self.drive(fake, "qualify", "disk7", on_confirm=fake.swap), 2)
        self.assertEqual(fake.launches, [])
        fake.macos.unmount_disk.assert_not_called()

    def test_identical_disk_swapped_between_workloads_stops_every_command(self) -> None:
        for command in ("scan", "bench", "qualify"):
            fake = FakeMacOS()
            self.assertEqual(self.drive(fake, command, "disk7", after_launch=fake.swap), 2)
            self.assertEqual(len(fake.launches), 1)

    def test_volume_mounted_between_workloads_stops_the_suite(self) -> None:
        for mount in (FakeMacOS.mount_partition, FakeMacOS.mount_apfs_volume):
            fake = FakeMacOS()
            self.assertEqual(self.drive(fake, "qualify", "disk7", after_launch=lambda f=fake, m=mount: m(f)), 2)
            self.assertEqual(len(fake.launches), 1)

    def test_unreadable_mount_evidence_starts_no_workload(self) -> None:
        for evidence in (
            None,
            [],
            ["disk7"],
            [{"DeviceIdentifier": "disk7", "Partitions": "none"}],
            [{"DeviceIdentifier": "disk7"}, {"DeviceIdentifier": "disk8", "APFSPhysicalStores": [{}]}],
            [
                {"DeviceIdentifier": "disk7"},
                {"DeviceIdentifier": "disk8", "APFSPhysicalStores": [{"DeviceIdentifier": "disk7s1"}]},
            ],
        ):
            fake = FakeMacOS()
            fake.disk_list = evidence
            self.assertEqual(self.drive(fake, "qualify", "disk7"), 2)
            self.assertEqual(fake.launches, [])

    def test_unknown_whole_disk_mount_state_starts_no_workload(self) -> None:
        fake = FakeMacOS()
        del fake.plist["Mounted"]
        self.assertEqual(self.drive(fake, "qualify", "disk7"), 2)
        self.assertEqual(fake.launches, [])

    def test_failed_unmount_starts_no_workload(self) -> None:
        fake = FakeMacOS()
        fake.macos.unmount_disk.side_effect = disk.DiskError("could not unmount /dev/disk7")
        self.assertEqual(self.drive(fake, "qualify", "disk7"), 2)
        self.assertEqual(fake.launches, [])

    def test_failed_workload_stops_qualification_without_flushing(self) -> None:
        fake = FakeMacOS()
        self.assertEqual(self.drive(fake, "qualify", "disk7", fail_at=0), 1)
        self.assertEqual(len(fake.launches), 1)
        fake.macos.flush_device_cache.assert_not_called()

    def test_scan_continues_to_the_tail_after_errors(self) -> None:
        fake = FakeMacOS()
        self.assertEqual(self.drive(fake, "scan", "disk7", fail_at=0), 1)
        self.assertEqual(len(fake.launches), 2)

    def test_failed_flush_fails_qualification_but_missing_support_does_not(self) -> None:
        fake = FakeMacOS()
        fake.macos.flush_device_cache.side_effect = disk.DiskError("could not flush")
        self.assertEqual(self.drive(fake, "qualify", "disk7"), 1)
        fake = FakeMacOS()
        fake.macos.flush_device_cache.return_value = False
        self.assertEqual(self.drive(fake, "qualify", "disk7"), 0)

    def test_existing_report_is_refused_before_any_workload(self) -> None:
        fake = FakeMacOS()
        self.assertEqual(self.drive(fake, "scan", "--report", __file__, "disk7"), 2)
        self.assertIn("already exists", self.stderr.getvalue())
        self.assertEqual(fake.launches, [])

    def test_non_interactive_run_needs_a_disk(self) -> None:
        with patch("tool.disk.core.sys.stdin") as stdin:
            stdin.isatty.return_value = False
            self.assertEqual(self.drive(FakeMacOS(), "scan"), 2)
        self.assertIn("not interactive", self.stderr.getvalue())

    def test_non_positive_seconds_is_an_error(self) -> None:
        self.assertEqual(self.drive(FakeMacOS(), "bench", "--seconds", "0", "disk7"), 2)
