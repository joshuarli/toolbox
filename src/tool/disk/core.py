"""Inspect, scan, benchmark and destructively qualify whole disks with fio.

Platform policy: this module holds pure logic (plist parsing, safety
validation, fio argv construction, report parsing) plus thin orchestration.
Every macOS specificity lives in :mod:`tool.disk.macos` behind a platform gate.
"""

from __future__ import annotations

import argparse
import enum
import json
import re
import secrets
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable, Mapping, Sequence
from dataclasses import asdict, dataclass
from datetime import UTC, datetime
from pathlib import Path

from tool.disk import macos, preflight
from tool.disk.errors import DiskError, SafetyError

DISK_RE = re.compile(r"^(?:/dev/)?(disk\d+)$")
ANY_DISK_IDENTIFIER_RE = re.compile(r"^(disk\d+)(?:s\d+)*$")
KIB = 1024
MIB = 1024 * KIB


@dataclass(frozen=True, slots=True)
class DiskInfo:
    identifier: str
    device_node: str
    whole_disk: bool
    writable: bool
    internal: bool | None
    ejectable: bool | None
    removable: bool | None
    removable_media: bool | None
    removable_media_or_external: bool | None
    mounted: bool | None
    bus_protocol: str
    media_name: str
    media_type: str
    total_size: int
    block_size: int
    solid_state: bool | None
    smart_status: str

    @classmethod
    def from_plist(cls, data: Mapping[str, object]) -> DiskInfo:
        identifier = data.get("DeviceIdentifier")
        if not isinstance(identifier, str) or not identifier:
            raise ValueError("diskutil plist is missing DeviceIdentifier")

        def boolean(key: str) -> bool:
            value = data.get(key, False)
            return value if isinstance(value, bool) else False

        def tri_boolean(key: str) -> bool | None:
            value = data.get(key)
            return value if isinstance(value, bool) else None

        def string(key: str) -> str:
            value = data.get(key, "")
            return value if isinstance(value, str) else ""

        def integer(key: str) -> int:
            value = data.get(key, 0)
            if isinstance(value, bool):
                return 0
            return value if isinstance(value, int) else 0

        def mounted_state() -> bool | None:
            mounted = data.get("Mounted")
            if isinstance(mounted, bool):
                return mounted
            mount_point = data.get("MountPoint")
            if isinstance(mount_point, str):
                return bool(mount_point)
            return None

        device_node = data.get("DeviceNode")
        if not isinstance(device_node, str) or not device_node:
            device_node = f"/dev/{identifier}"

        writable = boolean("Writable") and boolean("WritableMedia")

        return cls(
            identifier=identifier,
            device_node=device_node,
            whole_disk=boolean("WholeDisk"),
            writable=writable,
            internal=tri_boolean("Internal"),
            ejectable=tri_boolean("Ejectable"),
            removable=tri_boolean("Removable"),
            removable_media=tri_boolean("RemovableMedia"),
            removable_media_or_external=tri_boolean("RemovableMediaOrExternalDevice"),
            mounted=mounted_state(),
            bus_protocol=string("BusProtocol"),
            media_name=string("MediaName"),
            media_type=string("MediaType"),
            total_size=integer("TotalSize") or integer("Size"),
            block_size=integer("DeviceBlockSize"),
            solid_state=tri_boolean("SolidState"),
            smart_status=string("SMARTStatus"),
        )

    @property
    def raw_node(self) -> str:
        return f"/dev/r{self.identifier}"

    @property
    def is_removable_or_external(self) -> bool:
        # A built-in SD reader can report Internal=True while its media
        # remains ejectable/removable. External fixed media is accepted.
        # Absent or malformed flags carry no evidence, so only an explicit
        # False Internal or an explicit True removable flag grants access.
        if self.internal is None:
            return False
        return (
            not self.internal
            or self.ejectable is True
            or self.removable is True
            or self.removable_media is True
            or self.removable_media_or_external is True
        )


@dataclass(frozen=True, slots=True)
class Target:
    """One attachment of one disk; the registry ID changes when media is swapped or replugged."""

    info: DiskInfo
    registry_entry_id: int


@dataclass(frozen=True, slots=True)
class Extent:
    offset: int
    size: int
    block_size: int


class Direction(enum.Enum):
    """fio's names for the I/O patterns used here."""

    READ = "read"
    WRITE = "write"
    RANDOM_READ = "randread"
    RANDOM_WRITE = "randwrite"
    RANDOM_MIXED = "randrw"


class Verification(enum.Enum):
    WRITE_THEN_READ = enum.auto()
    READ_EXISTING = enum.auto()


@dataclass(frozen=True, slots=True)
class FioTest:
    name: str
    direction: Direction
    block_size: int
    runtime_seconds: int | None = None
    extent: Extent | None = None
    rwmixread: int | None = None
    verification: Verification | None = None
    seed: int | None = None

    @property
    def read_only(self) -> bool:
        return self.direction in {Direction.READ, Direction.RANDOM_READ}

    def argv(self, fio: str, raw_device: str, report: Path) -> list[str]:
        argv = [
            fio,
            f"--name={self.name}",
            f"--filename={raw_device}",
            "--ioengine=psync",
            "--direct=1",
            "--iodepth=1",
            "--output-format=json",
            f"--output={report}",
            "--eta=always",
            "--eta-interval=5",
            f"--rw={self.direction.value}",
            f"--bs={self.block_size}",
        ]
        if self.runtime_seconds is not None:
            argv.extend(["--time_based=1", f"--runtime={self.runtime_seconds}"])
            ramp_seconds = min(3, self.runtime_seconds // 10)
            if ramp_seconds:
                argv.append(f"--ramp_time={ramp_seconds}")
        if self.extent is not None:
            argv.extend([f"--offset={self.extent.offset}", f"--size={self.extent.size}"])
        if self.read_only:
            # Bare flag: fio 3.42 rejects `--readonly=1`.
            argv.extend(["--readonly", "--continue_on_error=read"])
        if self.rwmixread is not None:
            argv.append(f"--rwmixread={self.rwmixread}")
        if self.direction not in {Direction.READ, Direction.WRITE}:
            argv.append("--norandommap=1")
        if self.verification is not None:
            argv.extend(["--verify=crc32c", "--verify_state_save=0", "--continue_on_error=verify"])
            if self.verification is Verification.READ_EXISTING:
                argv.append("--verify_only=1")
            else:
                argv.append("--do_verify=1")
        if self.seed is not None:
            argv.append(f"--randseed={self.seed}")
        return argv


@dataclass(frozen=True, slots=True)
class IoStats:
    bytes: int
    bytes_per_second: int
    iops: float
    latency_p50_ns: int | None
    latency_p99_ns: int | None
    latency_p999_ns: int | None


@dataclass(frozen=True, slots=True)
class FioReport:
    errors: int
    read: IoStats
    write: IoStats


@dataclass(frozen=True, slots=True)
class TestResult:
    name: str
    elapsed_seconds: float
    failure: str | None = None
    note: str | None = None
    report: FioReport | None = None

    @property
    def passed(self) -> bool:
        return self.failure is None


def normalize_disk(value: str) -> str:
    value = value.strip()
    match = DISK_RE.fullmatch(value)
    if match:
        group = match.group(1)
        assert isinstance(group, str)
        return group
    if re.fullmatch(r"(?:/dev/)?disk\d+(?:s\d+)+", value):
        raise ValueError("target must be a whole disk, not a partition (use diskN)")
    raise ValueError("target must be in the form diskN or /dev/diskN")


def whole_disk_for_identifier(identifier: str) -> str | None:
    match = ANY_DISK_IDENTIFIER_RE.fullmatch(identifier)
    if match is None:
        return None
    group = match.group(1)
    assert isinstance(group, str)
    return group


def root_backing_disks_from_plists(
    root_info: Mapping[str, object],
    apfs_info: Mapping[str, object] | None,
) -> set[str]:
    root_id = root_info.get("DeviceIdentifier")
    parent = root_info.get("ParentWholeDisk")
    container_ref = root_info.get("APFSContainerReference")

    if isinstance(container_ref, str):
        if apfs_info is None:
            return set()
        containers = apfs_info.get("Containers")
        if not isinstance(containers, list):
            return set()
        for container in containers:
            if not isinstance(container, Mapping):
                continue
            volumes = container.get("Volumes")
            volume_ids: set[object] = set()
            if isinstance(volumes, list):
                volume_ids = {volume.get("DeviceIdentifier") for volume in volumes if isinstance(volume, Mapping)}
            if not (container.get("ContainerReference") == container_ref or root_id in volume_ids):
                continue
            stores = container.get("PhysicalStores")
            if not isinstance(stores, list):
                return set()
            result: set[str] = set()
            for store in stores:
                if not isinstance(store, Mapping):
                    return set()
                identifier = store.get("DeviceIdentifier")
                whole = whole_disk_for_identifier(identifier) if isinstance(identifier, str) else None
                if whole is None:
                    return set()
                result.add(whole)
            return result
        return set()

    if isinstance(parent, str):
        whole = whole_disk_for_identifier(parent)
        return {whole} if whole is not None else set()
    if isinstance(root_id, str):
        whole = whole_disk_for_identifier(root_id)
        return {whole} if whole is not None else set()
    return set()


def validate_readable(info: DiskInfo, physical_disks: set[str]) -> None:
    if not info.whole_disk:
        raise SafetyError(f"{info.identifier} is not a whole disk")
    if info.identifier not in physical_disks:
        raise SafetyError(f"{info.identifier} is not a physical whole disk")
    if info.total_size <= 0 or info.block_size <= 0 or info.total_size % info.block_size:
        raise SafetyError(f"diskutil reported invalid geometry for {info.identifier}")


def validate_erasable(info: DiskInfo, physical_disks: set[str], root_disks: set[str]) -> None:
    validate_readable(info, physical_disks)
    if not info.writable:
        raise SafetyError(f"{info.identifier} is not writable")
    if not info.is_removable_or_external:
        raise SafetyError(f"{info.identifier} is not removable/external; refusing it")
    if info.identifier in root_disks:
        raise SafetyError(f"{info.identifier} backs the running macOS system; refusing it")


def disk_info(target: str) -> DiskInfo:
    """Fetch and parse the macOS ``diskutil info`` plist for a target."""
    try:
        return DiskInfo.from_plist(macos.disk_info_plist(target))
    except ValueError as exc:
        raise DiskError(str(exc)) from exc


def physical_disks() -> set[str]:
    """Return macOS whole-disk identifiers reported as physical."""
    data = macos.physical_list_plist()
    value = data.get("WholeDisks")
    if not isinstance(value, list):
        raise SafetyError("diskutil did not return the physical WholeDisks list")
    result: set[str] = set()
    for item in value:
        if isinstance(item, str):
            result.add(item)
    if not result:
        raise SafetyError("diskutil reported no physical whole disks")
    return result


def root_backing_disks() -> set[str]:
    """Return the whole disks backing the running macOS root, fail-closed."""
    root = macos.root_info_plist()
    apfs: dict[str, object] | None = None
    if isinstance(root.get("APFSContainerReference"), str):
        apfs = macos.apfs_list_plist()
    result = root_backing_disks_from_plists(root, apfs)
    if not result:
        raise SafetyError("cannot prove which physical disk backs the running macOS root")
    return result


def require_readable(info: DiskInfo) -> None:
    validate_readable(info, physical_disks())


def require_erasable(info: DiskInfo) -> None:
    validate_erasable(info, physical_disks(), root_backing_disks())


def physical_disk_infos() -> list[DiskInfo]:
    infos: list[DiskInfo] = []
    for identifier in sorted(physical_disks()):
        try:
            infos.append(disk_info(identifier))
        except DiskError as exc:
            print(f"Skipping {identifier}: {exc}", file=sys.stderr)
    return infos


def refusal(info: DiskInfo, require: Callable[[DiskInfo], None]) -> str | None:
    try:
        require(info)
    except SafetyError as exc:
        return str(exc)
    return None


def format_disk(info: DiskInfo) -> str:
    size = format_size(info.total_size)
    detail = info.bus_protocol or info.media_type or "(unknown)"
    return f"{info.device_node} — {info.media_name or '(unknown)'} — {size} — {detail}"


def prompt_for_disk(
    disks: Sequence[DiskInfo],
    *,
    input_fn: Callable[[str], str] = input,
    output_fn: Callable[[str], None] = print,
) -> DiskInfo:
    if not disks:
        raise DiskError("no suitable disks found; connect one and try again")
    output_fn("Available disks:")
    for position, info in enumerate(disks, start=1):
        output_fn(f"  {position}) {format_disk(info)}")
    last = len(disks)
    while True:
        try:
            response = input_fn(f"Select a disk [1-{last}] (or q to quit): ")
        except EOFError as exc:
            raise DiskError("no disk selected") from exc
        text = response.strip().lower()
        if text in {"q", "quit", "exit"}:
            raise DiskError("cancelled by user")
        if text.isdecimal() and 1 <= int(text) <= last:
            return disks[int(text) - 1]
        output_fn(f"Enter a number 1-{last} or q to quit.")


def select_target(disk: str | None, require: Callable[[DiskInfo], None]) -> Target:
    """Resolve an argument or an interactive choice to an eligible attached disk."""
    if disk is None:
        if not sys.stdin.isatty():
            raise DiskError("no disk specified and stdin is not interactive; pass diskN explicitly")
        eligible = [info for info in physical_disk_infos() if refusal(info, require) is None]
        identifier = prompt_for_disk(eligible).identifier
    else:
        try:
            identifier = normalize_disk(disk)
        except ValueError as exc:
            raise DiskError(str(exc)) from exc
    registry_entry_id = macos.registry_entry_id(identifier)
    info = disk_info(identifier)
    require(info)
    return Target(info, registry_entry_id)


def format_size(size: int) -> str:
    return f"{size / 1e9:.2f} GB ({size / 2**30:.2f} GiB)"


def format_duration(seconds: float) -> str:
    rounded = round(seconds)
    hours, remainder = divmod(rounded, 3600)
    minutes, secs = divmod(remainder, 60)
    if hours:
        return f"{hours}h {minutes:02d}m {secs:02d}s"
    if minutes:
        return f"{minutes}m {secs:02d}s"
    return f"{secs}s"


def full_capacity_extents(info: DiskInfo) -> list[tuple[str, Extent]]:
    """Cover the whole device; fio skips a trailing partial block, so it gets its own extent."""
    aligned = info.total_size - info.total_size % MIB
    extents: list[tuple[str, Extent]] = []
    if aligned:
        extents.append(("", Extent(0, aligned, MIB)))
    if aligned != info.total_size:
        extents.append(("-tail", Extent(aligned, info.total_size - aligned, info.block_size)))
    return extents


def read_benchmarks(seconds: int) -> list[FioTest]:
    return [
        FioTest("seq-read-1m", Direction.READ, MIB, runtime_seconds=seconds),
        FioTest("rand-read-4k", Direction.RANDOM_READ, 4 * KIB, runtime_seconds=seconds),
    ]


def write_benchmarks(seconds: int) -> list[FioTest]:
    return [
        FioTest("seq-write-1m", Direction.WRITE, MIB, runtime_seconds=seconds),
        FioTest("rand-write-4k", Direction.RANDOM_WRITE, 4 * KIB, runtime_seconds=seconds),
        FioTest("rand-70r30w-4k", Direction.RANDOM_MIXED, 4 * KIB, runtime_seconds=seconds, rwmixread=70),
    ]


def scan_tests(info: DiskInfo) -> list[FioTest]:
    return [
        FioTest(f"full-read{suffix}", Direction.READ, extent.block_size, extent=extent)
        for suffix, extent in full_capacity_extents(info)
    ]


def integrity_tests(info: DiskInfo) -> list[FioTest]:
    """Write and verify with a fresh seed, so blocks left by an earlier run fail."""
    seed = secrets.randbits(31)
    return [
        FioTest(
            f"full-integrity{suffix}",
            Direction.WRITE,
            extent.block_size,
            extent=extent,
            verification=Verification.WRITE_THEN_READ,
            seed=seed,
        )
        for suffix, extent in full_capacity_extents(info)
    ]


def verify_only_tests(info: DiskInfo) -> list[FioTest]:
    return [
        FioTest(
            f"verify-only{suffix}",
            Direction.WRITE,
            extent.block_size,
            extent=extent,
            verification=Verification.READ_EXISTING,
        )
        for suffix, extent in full_capacity_extents(info)
    ]


def confirm_target(
    identifier: str,
    *,
    verify_only: bool,
    input_fn: Callable[[str], str] = input,
) -> None:
    verb = "VERIFY" if verify_only else "ERASE"
    expected = f"{verb} {identifier}"
    response = input_fn(f"Type exactly {expected!r} to continue: ")
    if response != expected:
        raise DiskError("confirmation did not match")


def _tri_state_label(value: bool | None) -> str:
    if value is None:
        return "unknown"
    return "yes" if value else "no"


def print_disk(info: DiskInfo) -> None:
    medium = {True: "solid state", False: "rotational", None: "unknown"}[info.solid_state]
    smart = info.smart_status
    if smart in {"", "Not Supported"}:
        smart = "unavailable (this says nothing about health)"
    print(f"device:     {info.device_node}")
    print(f"raw device: {info.raw_node}")
    print(f"media:      {info.media_name or '(unknown)'}")
    print(f"medium:     {medium}")
    print(f"protocol:   {info.bus_protocol or '(unknown)'}")
    print(f"capacity:   {format_size(info.total_size)}")
    print(f"block size: {info.block_size} bytes")
    print(f"internal:   {_tri_state_label(info.internal)}")
    print(f"ejectable:  {_tri_state_label(info.ejectable)}")
    print(f"SMART:      {smart}")


def _identity(info: DiskInfo) -> tuple[object, ...]:
    return (
        info.identifier,
        info.device_node,
        info.total_size,
        info.block_size,
        info.media_name,
        info.bus_protocol,
        info.internal,
        info.ejectable,
        info.removable,
    )


def _same_disk(expected: Target) -> DiskInfo:
    identifier = expected.info.identifier
    current = disk_info(identifier)
    if (
        macos.registry_entry_id(identifier) != expected.registry_entry_id
        or _identity(current) != _identity(expected.info)
    ):
        raise SafetyError(f"{identifier} is no longer the disk that was selected")
    return current


def _entries(value: object, description: str) -> list[Mapping[object, object]]:
    if not isinstance(value, list) or not all(isinstance(item, Mapping) for item in value):
        raise SafetyError(f"diskutil returned an unreadable {description} list; cannot prove what is mounted")
    return [item for item in value if isinstance(item, Mapping)]


def mounted_volumes(identifier: str) -> list[str]:
    """Return mounted partitions and APFS volumes stored on a whole disk, fail-closed."""
    disks = _entries(macos.disk_list_plist().get("AllDisksAndPartitions"), "disk")
    if not any(disk.get("DeviceIdentifier") == identifier for disk in disks):
        raise SafetyError(f"diskutil did not list {identifier}; cannot prove what is mounted")
    volumes: list[Mapping[object, object]] = []
    for disk in disks:
        if disk.get("DeviceIdentifier") == identifier:
            volumes.append(disk)
            volumes.extend(_entries(disk.get("Partitions", []), "partition"))
        for store in _entries(disk.get("APFSPhysicalStores", []), "APFS store"):
            store_id = store.get("DeviceIdentifier")
            whole = whole_disk_for_identifier(store_id) if isinstance(store_id, str) else None
            if whole is None:
                raise SafetyError("diskutil returned an unreadable APFS store; cannot prove what is mounted")
            if whole == identifier:
                volumes.extend(_entries(disk.get("APFSVolumes"), "APFS volume"))
    return [str(volume.get("DeviceIdentifier")) for volume in volumes if volume.get("MountPoint")]


def revalidate_readable(expected: Target) -> None:
    require_readable(_same_disk(expected))


def revalidate_erasable(expected: Target) -> None:
    require_erasable(_same_disk(expected))


def revalidate_unmounted(expected: Target) -> None:
    """Prove the same eligible, unmounted disk before raw access."""
    current = _same_disk(expected)
    require_erasable(current)
    if current.mounted is not False:
        raise SafetyError(f"{current.identifier} is not proven unmounted; refusing raw access")
    mounted = mounted_volumes(current.identifier)
    if mounted:
        raise SafetyError(
            f"{current.identifier} has mounted volumes ({', '.join(mounted)}); refusing raw access"
        )


def _number(data: Mapping[object, object], key: str) -> float:
    value = data.get(key)
    if isinstance(value, bool) or not isinstance(value, int | float):
        raise DiskError(f"fio report is missing {key}")
    return value


def _mapping(data: Mapping[object, object], key: str) -> Mapping[object, object]:
    value = data.get(key)
    if not isinstance(value, Mapping):
        raise DiskError(f"fio report is missing {key}")
    return dict(value)


def _io_stats(data: Mapping[object, object]) -> IoStats:
    latency = data.get("clat_ns")
    percentiles = latency.get("percentile") if isinstance(latency, Mapping) else None

    def percentile(key: str) -> int | None:
        value = percentiles.get(key) if isinstance(percentiles, Mapping) else None
        return value if isinstance(value, int) else None

    return IoStats(
        bytes=int(_number(data, "io_bytes")),
        bytes_per_second=int(_number(data, "bw_bytes")),
        iops=float(_number(data, "iops")),
        latency_p50_ns=percentile("50.000000"),
        latency_p99_ns=percentile("99.000000"),
        latency_p999_ns=percentile("99.900000"),
    )


def parse_fio_report(text: str) -> FioReport:
    """Parse fio's JSON output, which error messages can precede."""
    start = 0 if text.startswith("{") else text.find("\n{\n")
    try:
        data = json.loads(text[start:]) if start >= 0 else None
    except json.JSONDecodeError as exc:
        raise DiskError("fio wrote an unreadable report") from exc
    jobs = data.get("jobs") if isinstance(data, Mapping) else None
    if not isinstance(jobs, list) or len(jobs) != 1 or not isinstance(jobs[0], Mapping):
        raise DiskError("fio wrote no report for the workload")
    job = jobs[0]
    # With continue_on_error, fio exits 0 and only total_err records the errors.
    errors = int(_number(job, "total_err")) if "total_err" in job else 0
    if _number(job, "error"):
        errors = max(errors, 1)
    return FioReport(errors, _io_stats(_mapping(job, "read")), _io_stats(_mapping(job, "write")))


def workload_failure(test: FioTest, returncode: int, report: FioReport) -> str | None:
    if report.errors:
        return f"{report.errors} I/O or verification error(s)"
    if returncode != 0:
        return f"fio exit {returncode}"
    if test.extent is not None:
        covered = report.read.bytes
        if test.verification is Verification.WRITE_THEN_READ:
            covered = min(covered, report.write.bytes)
        if covered != test.extent.size:
            return f"covered {covered} of {test.extent.size} bytes"
    return None


def run_test(test: FioTest, fio: str, raw_device: str) -> TestResult:
    print(f"\n{' ' + test.name + ' ':=^72}\n")
    report: FioReport | None = None
    with tempfile.TemporaryDirectory(prefix="tool-disk-") as scratch:
        output = Path(scratch) / "fio.json"
        output.touch()
        started = time.monotonic()
        returncode = macos.run_privileged(test.argv(fio, raw_device, output))
        elapsed = time.monotonic() - started
        try:
            report = parse_fio_report(output.read_text(errors="replace"))
            failure = workload_failure(test, returncode, report)
        except DiskError as exc:
            failure = f"fio exit {returncode}; {exc}"
    result = TestResult(test.name, elapsed, failure=failure, report=report)
    print(f"\n{format_result(result)}")
    return result


def _stop_caffeinate(process: subprocess.Popen[bytes]) -> None:
    process.terminate()
    try:
        process.wait(timeout=2)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


def execute_suite(
    target: Target,
    fio: str,
    tests: Sequence[FioTest],
    revalidate: Callable[[Target], None],
    *,
    keep_going: bool = False,
) -> list[TestResult]:
    """Run workloads in order, proving the target again before each one."""
    results: list[TestResult] = []
    caffeinate = macos.start_caffeinate()
    try:
        for test in tests:
            revalidate(target)
            result = run_test(test, fio, target.info.raw_node)
            results.append(result)
            if not result.passed and not keep_going:
                print(f"\nStopping after {test.name} failed; no further workload will start.")
                break
    finally:
        _stop_caffeinate(caffeinate)
    return results


def flush_target(target: Target) -> TestResult:
    revalidate_unmounted(target)
    started = time.monotonic()
    failure = note = None
    try:
        if not macos.flush_device_cache(target.info.raw_node):
            note = "not supported by this device"
    except DiskError as exc:
        failure = str(exc)
    return TestResult("flush-device-cache", time.monotonic() - started, failure=failure, note=note)


def _format_latency(nanoseconds: int | None) -> str:
    return "n/a" if nanoseconds is None else f"{nanoseconds / 1e6:.2f} ms"


def format_result(result: TestResult) -> str:
    status = "PASS" if result.failure is None else f"FAIL ({result.failure})"
    note = f" ({result.note})" if result.note is not None else ""
    lines = [f"{result.name:<24} {status}{note} [{format_duration(result.elapsed_seconds)}]"]
    if result.report is not None:
        for label, stats in (("read", result.report.read), ("write", result.report.write)):
            if stats.bytes:
                lines.append(
                    f"  {label:<5} {stats.bytes_per_second / 1e6:.1f} MB/s, {stats.iops:.0f} IOPS, "
                    f"latency p50 {_format_latency(stats.latency_p50_ns)}, "
                    f"p99 {_format_latency(stats.latency_p99_ns)}, "
                    f"p99.9 {_format_latency(stats.latency_p999_ns)}"
                )
    return "\n".join(lines)


def check_report_path(path: Path | None) -> None:
    if path is None:
        return
    if path.exists():
        raise DiskError(f"report already exists: {path}")
    if not path.parent.is_dir():
        raise DiskError(f"report directory does not exist: {path.parent}")


def write_report(
    path: Path,
    command: str,
    target: Target,
    environment: preflight.PreflightInfo,
    results: Sequence[TestResult],
) -> None:
    document = {
        "command": command,
        "finished_at": datetime.now(UTC).isoformat(timespec="seconds"),
        "fio_version": environment.fio_version,
        "macos_version": environment.macos_version,
        "disk": asdict(target.info),
        "passed": all(result.passed for result in results),
        "results": [{**asdict(result), "passed": result.passed} for result in results],
    }
    text = json.dumps(document, indent=2) + "\n"
    try:
        with path.open("x") as handle:
            try:
                handle.write(text)
                handle.flush()
            except BaseException:
                path.unlink()
                raise
    except OSError as exc:
        raise DiskError(f"could not write report {path}: {exc}") from exc
    print(f"\nReport: {path}")


def _finish(
    args: argparse.Namespace,
    command: str,
    target: Target,
    environment: preflight.PreflightInfo,
    results: Sequence[TestResult],
) -> bool:
    passed = all(result.passed for result in results)
    print(f"\n{' SUMMARY ':=^72}\n")
    for result in results:
        print(format_result(result))
    print(f"\nOVERALL: {'PASS' if passed else 'FAIL'}")
    if args.report is not None:
        write_report(args.report, command, target, environment, results)
    return passed


def _require_positive_seconds(seconds: int) -> None:
    if seconds <= 0:
        raise DiskError("--seconds must be > 0")


def list_disks(_args: argparse.Namespace) -> int:
    preflight.check_platform()
    for info in physical_disk_infos():
        reason = refusal(info, require_erasable)
        print(format_disk(info))
        print(f"  qualify: {'eligible (erases the disk)' if reason is None else reason}")
    return 0


def show_info(args: argparse.Namespace) -> int:
    preflight.check_platform()
    info = select_target(args.disk, require_readable).info
    print_disk(info)
    reason = refusal(info, require_erasable)
    print(f"qualify:    {'eligible (erases the disk)' if reason is None else reason}")
    return 0


def _run_read_only(args: argparse.Namespace, command: str, tests: Callable[[DiskInfo], list[FioTest]]) -> int:
    environment = preflight.run_preflight()
    check_report_path(args.report)
    target = select_target(args.disk, require_readable)
    print_disk(target.info)
    print("\nREAD ONLY: nothing is written, and mounted volumes stay mounted.")
    results = execute_suite(
        target, environment.fio_path, tests(target.info), revalidate_readable, keep_going=True
    )
    return 0 if _finish(args, command, target, environment, results) else 1


def scan(args: argparse.Namespace) -> int:
    return _run_read_only(args, "scan", scan_tests)


def bench(args: argparse.Namespace) -> int:
    _require_positive_seconds(args.seconds)
    return _run_read_only(args, "bench", lambda _info: read_benchmarks(args.seconds))


def qualify(args: argparse.Namespace) -> int:
    verify_only = bool(args.verify_only)
    _require_positive_seconds(args.seconds)
    environment = preflight.run_preflight()
    check_report_path(args.report)
    target = select_target(args.disk, require_erasable)
    info = target.info
    print_disk(info)
    if verify_only:
        print("\nVERIFY ONLY: fio will read and check data from a previous qualification.")
    else:
        print("\nWARNING: THIS WILL DESTROY ALL DATA ON THE DEVICE.")
    confirm_target(info.identifier, verify_only=verify_only)
    revalidate_erasable(target)
    macos.unmount_disk(info.device_node)
    raw_path = Path(info.raw_node)
    if not raw_path.is_char_device():
        raise SafetyError(f"raw character device is unavailable: {info.raw_node}")

    if verify_only:
        tests = verify_only_tests(info)
    else:
        tests = [*read_benchmarks(args.seconds), *write_benchmarks(args.seconds), *integrity_tests(info)]
    results = execute_suite(
        target, environment.fio_path, tests, revalidate_unmounted, keep_going=verify_only
    )
    if not verify_only and all(result.passed for result in results):
        results.append(flush_target(target))

    command = "qualify --verify-only" if verify_only else "qualify"
    passed = _finish(args, command, target, environment, results)
    if not passed:
        print("Do not trust this disk.")
    print("Performance is not graded. The disk is left unmounted.")
    if passed and not verify_only:
        print("\nTo check that the data survives a power cycle:")
        print(f"  diskutil eject {info.device_node}")
        print("  physically remove and reinsert the disk; find its new diskN; then:")
        print("  tool disk qualify --verify-only diskN")
    return 0 if passed else 1


def run(args: argparse.Namespace) -> int:
    commands: dict[str | None, Callable[[argparse.Namespace], int]] = {
        None: list_disks,
        "info": show_info,
        "scan": scan,
        "bench": bench,
        "qualify": qualify,
    }
    return commands[args.disk_command](args)
