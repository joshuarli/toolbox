from __future__ import annotations

import contextlib
import io
import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / "src"))

from tool.disk import core  # noqa: E402
from tool.disk import preflight  # noqa: E402

XSH_REVISION = "12ec751eb459b63b7dc98f3336f4f07507a530ba"
FIO_ORACLE_COMMIT = "ab77643023f5d7e3c1b71a7576a564f368bf577a"

REAL_DISK4: dict[str, object] = {
    "BusProtocol": "Secure Digital",
    "DeviceBlockSize": 512,
    "DeviceIdentifier": "disk4",
    "DeviceNode": "/dev/disk4",
    "Ejectable": True,
    "Internal": True,
    "MediaName": "Built In SDXC Reader",
    "MediaType": "Generic",
    "MountPoint": "",
    "Removable": True,
    "RemovableMedia": True,
    "RemovableMediaOrExternalDevice": True,
    "SMARTStatus": "Not Supported",
    "Size": 1990197248,
    "TotalSize": 1990197248,
    "WholeDisk": True,
    "Writable": True,
    "WritableMedia": True,
}

DISK7: dict[str, object] = {
    "DeviceIdentifier": "disk7",
    "DeviceNode": "/dev/disk7",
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
    "SolidState": True,
    "SMARTStatus": "Verified",
    "Partitions": [
        {
            "DeviceIdentifier": "disk7s1",
            "Size": 32_000_000_000,
            "MountPoint": "/Volumes/Reader",
            "FilesystemType": "ExFAT",
        },
        {
            "DeviceIdentifier": "disk7s2",
            "Size": 31_000_000_000,
            "MountPoint": "",
            "FilesystemType": "MS-DOS FAT32",
        },
    ],
}

DISK0: dict[str, object] = {
    "DeviceIdentifier": "disk0",
    "DeviceNode": "/dev/disk0",
    "WholeDisk": True,
    "Writable": True,
    "WritableMedia": True,
    "Internal": True,
    "Ejectable": False,
    "Removable": False,
    "RemovableMedia": False,
    "RemovableMediaOrExternalDevice": False,
    "BusProtocol": "Apple Fabric",
    "MediaName": "APPLE SSD AP2048Z",
    "MediaType": "Solid State",
    "TotalSize": 2_001_123_456_768,
    "DeviceBlockSize": 4096,
    "SolidState": True,
    "SMARTStatus": "Verified",
}

LINUX_SDB: dict[str, object] = {
    "DeviceIdentifier": "sdb",
    "DeviceNode": "/dev/sdb",
    "WholeDisk": True,
    "Writable": True,
    "WritableMedia": True,
    "Internal": False,
    "Ejectable": True,
    "Removable": True,
    "RemovableMedia": False,
    "RemovableMediaOrExternalDevice": True,
    "Mounted": False,
    "BusProtocol": "USB",
    "MediaName": "",
    "MediaType": "",
    "TotalSize": 128_000_000_000,
    "DeviceBlockSize": 512,
    "SolidState": False,
    "SMARTStatus": "Verified",
    "TransportSpeedMbps": 480.0,
    "TransportPath": "1-2.3",
    "SerialNumber": "ABC123",
    "TransportVersion": "2.00",
    "IOScheduler": "mq-deadline",
    "Partitions": [
        {
            "DeviceIdentifier": "sdb1",
            "Size": 127_000_000_000,
            "MountPoint": "",
            "FilesystemType": "exfat",
        }
    ],
}


def info_stdout(plist: dict[str, object], physical: set[str], root: set[str]) -> str:
    info = core.DiskInfo.from_plist(plist)
    buffer = io.StringIO()
    with contextlib.redirect_stdout(buffer):
        core.print_disk(info)
    reason = core.refusal(info, lambda i: core.validate_erasable(i, physical, root))
    qualify = "eligible (erases the disk)" if reason is None else reason
    return buffer.getvalue() + f"qualify:    {qualify}\n\n"


def list_stdout(plists: list[dict[str, object]], physical: set[str], root: set[str]) -> str:
    by_id = {str(p["DeviceIdentifier"]): core.DiskInfo.from_plist(p) for p in plists}
    lines = []
    for identifier in sorted(physical):
        info = by_id[identifier]
        reason = core.refusal(info, lambda i: core.validate_erasable(i, physical, root))
        qualify = "eligible (erases the disk)" if reason is None else reason
        lines.append(core.format_disk(info) + "\n")
        lines.append(f"  qualify: {qualify}\n")
    return "".join(lines)


def write_fixture(name: str, plists: list[object], physical: list[str], root: list[str]) -> str:
    document = {"disks": plists, "physical": physical, "root": root}
    (HERE / f"{name}.json").write_text(json.dumps(document, indent=2) + "\n")
    return f"{name}.json"


def fio_argv(test: core.FioTest) -> list[str]:
    return test.argv("fio", "/dev/rdisk7", Path("/report.json"))


def build_cases() -> list[dict[str, object]]:
    cases: list[dict[str, object]] = []
    mac_physical = {"disk0", "disk4", "disk7"}
    mac_root = {"disk0"}
    cases.append({
        "name": "mac-info-disk7",
        "kind": "info",
        "fixture": write_fixture("mac-info", [DISK7], ["disk0", "disk4", "disk7"], ["disk0"]),
        "args": ["disk7"],
        "expected_stdout": info_stdout(DISK7, mac_physical, mac_root),
        "expected_stderr": "",
        "expected_exit": 0,
    })
    cases.append({
        "name": "real-sd-info-disk4",
        "kind": "info",
        "fixture": write_fixture("real-sd", [REAL_DISK4], ["disk0", "disk4", "disk7"], ["disk0"]),
        "args": ["disk4"],
        "expected_stdout": info_stdout(REAL_DISK4, mac_physical, mac_root),
        "expected_stderr": "",
        "expected_exit": 0,
    })
    cases.append({
        "name": "mac-list",
        "kind": "list",
        "fixture": write_fixture("mac-list", [DISK0, REAL_DISK4, DISK7], ["disk0", "disk4", "disk7"], ["disk0"]),
        "args": [],
        "expected_stdout": list_stdout([DISK0, REAL_DISK4, DISK7], mac_physical, mac_root),
        "expected_stderr": "",
        "expected_exit": 0,
    })
    cases.append({
        "name": "linux-info-sdb",
        "kind": "info",
        "fixture": write_fixture("linux-info", [LINUX_SDB], ["sdb"], []),
        "args": ["sdb"],
        "expected_stdout": info_stdout(LINUX_SDB, {"sdb"}, set()),
        "expected_stderr": "",
        "expected_exit": 0,
    })
    disk9 = dict(DISK7)
    disk9["DeviceIdentifier"] = "disk9"
    disk9["DeviceNode"] = "/dev/disk9"
    refusal_info = core.DiskInfo.from_plist(disk9)
    try:
        core.validate_readable(refusal_info, mac_physical)
        refusal_msg = ""
    except Exception as exc:
        refusal_msg = str(exc)
    cases.append({
        "name": "info-refuses-nonphysical",
        "kind": "info",
        "fixture": write_fixture("nonphysical", [disk9], ["disk0", "disk4", "disk7"], ["disk0"]),
        "args": ["disk9"],
        "expected_stdout": "",
        "expected_stderr": f"ERROR: {refusal_msg}\n",
        "expected_exit": 2,
    })
    for name, value in [
        ("normalize-partition-mac", "disk7s1"),
        ("normalize-partition-linux", "sdb1"),
        ("normalize-partition-nvme", "nvme0n1p1"),
        ("normalize-raw-mac", "/dev/rdisk7"),
        ("normalize-invalid", "bogus"),
    ]:
        try:
            core.normalize_disk(value)
            message = ""
        except ValueError as exc:
            message = str(exc)
        cases.append({
            "name": name,
            "kind": "info",
            "fixture": write_fixture("empty", [], [], []),
            "args": [value],
            "expected_stdout": "",
            "expected_stderr": f"ERROR: {message}\n",
            "expected_exit": 2,
        })
    cases.append({
        "name": "normalize-duplicate",
        "kind": "info",
        "fixture": write_fixture("real-sd", [REAL_DISK4], ["disk0", "disk4", "disk7"], ["disk0"]),
        "args": ["disk4", "disk4"],
        "expected_stdout": "",
        "expected_stderr": "ERROR: duplicate disk: disk4\n",
        "expected_exit": 2,
    })
    return cases


def build_fio_cases() -> list[dict[str, object]]:
    info64 = core.DiskInfo.from_plist({**DISK7, "TotalSize": 64_000_000_000})
    info100 = core.DiskInfo.from_plist({**DISK7, "TotalSize": 100 * 1024**3})
    cases: list[dict[str, object]] = []
    for test in core.read_benchmarks(5) + core.write_benchmarks(5):
        cases.append({"name": test.name, "argv": fio_argv(test)})
    for test in core.scan_tests(info64):
        cases.append({"name": test.name, "argv": fio_argv(test)})
    for suffix, extent in core.full_capacity_extents(info64):
        test = core.FioTest(
            f"full-integrity{suffix}",
            core.Direction.WRITE,
            extent.block_size,
            extent=extent,
            verification=core.Verification.WRITE_THEN_READ,
            seed=987654321,
        )
        cases.append({"name": test.name, "argv": fio_argv(test)})
    for suffix, extent in core.full_capacity_extents(info64):
        test = core.FioTest(
            f"verify-only{suffix}",
            core.Direction.WRITE,
            extent.block_size,
            extent=extent,
            verification=core.Verification.READ_EXISTING,
        )
        cases.append({"name": test.name, "argv": fio_argv(test)})
    sampled = core.sampled_extents(info100)
    cases.append({
        "name": "sampled-extents-100gib",
        "extents": [
            {"suffix": suffix, "offset": e.offset, "size": e.size, "block_size": e.block_size}
            for suffix, e in sampled
        ],
    })
    suffix, extent = sampled[0]
    test = core.FioTest(
        f"sampled-integrity{suffix}",
        core.Direction.WRITE,
        extent.block_size,
        extent=extent,
        verification=core.Verification.WRITE_THEN_READ,
        seed=987654321,
    )
    cases.append({"name": test.name, "argv": fio_argv(test)})
    return cases


def build_report_case() -> dict[str, object]:
    import tempfile

    info = core.DiskInfo.from_plist(DISK7)
    target = core.Target(info, registry_entry_id=42)
    result = core.TestResult(
        "seq-read-1m",
        1.25,
        report=core.FioReport(
            errors=0,
            read=core.IoStats(bytes=1048576, bytes_per_second=500000000, iops=476.0,
                              latency_p50_ns=1000, latency_p99_ns=2000, latency_p999_ns=3000),
            write=core.IoStats(bytes=0, bytes_per_second=0, iops=0.0,
                               latency_p50_ns=None, latency_p99_ns=None, latency_p999_ns=None),
        ),
    )
    with tempfile.TemporaryDirectory() as scratch:
        path = Path(scratch) / "report.json"
        import contextlib as _ctx

        with _ctx.redirect_stdout(io.StringIO()):
            core.write_report(
                path,
                "qualify --verify-only --sampled",
                [(target, [result])],
                preflight.PreflightInfo(
                    platform="macOS 26.5.2",
                    fio_path="/opt/homebrew/bin/fio",
                    fio_version="fio-3.42",
                ),
            )
        document = json.loads(path.read_text())
    return {
        "name": "report-shape",
        "kind": "report",
        "top_keys": sorted(document),
        "command": document["command"],
        "fio_version": document["fio_version"],
        "platform": document["platform"],
        "passed": document["passed"],
        "disk_keys": sorted(document["disks"][0]),
        "result_keys": sorted(document["disks"][0]["results"][0]),
        "disk_field_keys": sorted(document["disks"][0]["disk"]),
    }


def build_help_cases() -> dict[str, object]:
    helps: dict[str, str] = {}
    wanted = {
        "tool": ["--help"],
        "disk": ["disk", "--help"],
        "info": ["disk", "info", "--help"],
        "scan": ["disk", "scan", "--help"],
        "bench": ["disk", "bench", "--help"],
        "qualify": ["disk", "qualify", "--help"],
        "shred": ["disk", "shred", "--help"],
    }
    help_dir = HERE / "help"
    help_dir.mkdir(exist_ok=True)
    for name, argv in wanted.items():
        proc = subprocess.run(
            ["uv", "run", "tool", *argv],
            cwd=ROOT, capture_output=True, text=True, check=True,
        )
        (help_dir / f"{name}.txt").write_text(proc.stdout)
        helps[name] = f"help/{name}.txt"
    return {"name": "help-texts", "kind": "help", "files": helps}


def main() -> int:
    manifest = {
        "pins": {
            "xsh_revision": XSH_REVISION,
            "fio_oracle_commit": FIO_ORACLE_COMMIT,
            "fio_oracle_tag": "fio-3.42",
        },
        "cases": build_cases(),
        "fio_cases": build_fio_cases(),
        "report_case": build_report_case(),
        "help_case": build_help_cases(),
    }
    (HERE / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"wrote {HERE / 'manifest.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


