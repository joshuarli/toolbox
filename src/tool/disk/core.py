"""Inspect, scan, benchmark, qualify and shred whole disks.

Platform policy: this module holds disk description parsing, safety
validation, workload construction and command orchestration. Every platform
specificity lives in the selected backend module (:mod:`tool.disk.macos` on
Darwin, :mod:`tool.disk.linux` on Linux), which speaks the same helper shapes.
"""

from __future__ import annotations

import argparse
import contextlib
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

from tool.disk import ShredMode, preflight
from tool.disk import linux as _linux_backend
from tool.disk import macos as _macos_backend
from tool.disk.errors import DiskError, SafetyError

backend = _macos_backend if sys.platform == "darwin" else _linux_backend

_WHOLE_IDENTIFIER = r"(?:disk\d+|sd[a-z]+|vd[a-z]+|xvd[a-z]+|nvme\d+n\d+|mmcblk\d+)"
DISK_RE = re.compile(rf"^(?:/dev/)?({_WHOLE_IDENTIFIER})$")
_PARTITION_RE = re.compile(
    r"^(?:/dev/)?(?:disk\d+(?:s\d+)+|(?:sd[a-z]+|vd[a-z]+|xvd[a-z]+)\d+|nvme\d+n\d+p\d+|mmcblk\d+p\d+)$"
)
ANY_DISK_IDENTIFIER_RE = re.compile(rf"^({_WHOLE_IDENTIFIER})(?:s\d+|p\d+|\d+)*$")
KIB = 1024
MIB = 1024 * KIB


@dataclass(frozen=True, slots=True)
class PartitionInfo:
    identifier: str
    size: int
    mountpoint: str
    filesystem: str


@dataclass(frozen=True, slots=True)
class DiskInfo:
    identifier: str
    device_node: str
    raw_node: str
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
    transport_speed_mbps: float | None = None
    transport_path: str = ""
    serial_number: str = ""
    transport_version: str = ""
    io_scheduler: str = ""
    partitions: tuple[PartitionInfo, ...] = ()

    @classmethod
    def from_plist(cls, data: Mapping[str, object]) -> DiskInfo:
        identifier = data.get("DeviceIdentifier")
        if not isinstance(identifier, str) or not identifier:
            raise ValueError("disk description is missing DeviceIdentifier")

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

        def number(key: str) -> float | None:
            value = data.get(key)
            if isinstance(value, bool):
                return None
            return float(value) if isinstance(value, int | float) else None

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
        raw_node = data.get("RawNode")
        if not isinstance(raw_node, str) or not raw_node:
            raw_node = f"/dev/r{identifier}"

        writable = boolean("Writable") and boolean("WritableMedia")

        def partitions() -> tuple[PartitionInfo, ...]:
            raw = data.get("Partitions")
            if not isinstance(raw, list):
                return ()
            result: list[PartitionInfo] = []
            for entry in raw:
                if not isinstance(entry, Mapping):
                    continue
                identifier_value = entry.get("DeviceIdentifier")
                size_value = entry.get("Size")
                mountpoint_value = entry.get("MountPoint")
                filesystem_value = entry.get("FilesystemType")
                result.append(
                    PartitionInfo(
                        identifier=identifier_value if isinstance(identifier_value, str) else "",
                        size=size_value
                        if isinstance(size_value, int) and not isinstance(size_value, bool)
                        else 0,
                        mountpoint=mountpoint_value if isinstance(mountpoint_value, str) else "",
                        filesystem=filesystem_value if isinstance(filesystem_value, str) else "",
                    )
                )
            return tuple(result)

        return cls(
            identifier=identifier,
            device_node=device_node,
            raw_node=raw_node,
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
            transport_speed_mbps=number("TransportSpeedMbps"),
            transport_path=string("TransportPath"),
            serial_number=string("SerialNumber"),
            transport_version=string("TransportVersion"),
            io_scheduler=string("IOScheduler"),
            partitions=partitions(),
        )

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
    if _PARTITION_RE.fullmatch(value):
        raise ValueError("target must be a whole disk, not a partition (use the whole-disk identifier, e.g. diskN or sdb)")
    raise ValueError("target must be a whole disk identifier: diskN, sdb, nvme0n1, mmcblk0 or /dev/<identifier>")


def whole_disk_for_identifier(identifier: str) -> str | None:
    match = ANY_DISK_IDENTIFIER_RE.fullmatch(identifier)
    if match is None:
        return None
    group = match.group(1)
    assert isinstance(group, str)
    return group


root_backing_disks_from_plists = _macos_backend.root_backing_disks_from_plists


def validate_readable(info: DiskInfo, physical_disks: set[str]) -> None:
    if not info.whole_disk:
        raise SafetyError(f"{info.identifier} is not a whole disk")
    if info.identifier not in physical_disks:
        raise SafetyError(f"{info.identifier} is not a physical whole disk")
    if info.total_size <= 0 or info.block_size <= 0 or info.total_size % info.block_size:
        raise SafetyError(f"reported invalid geometry for {info.identifier}")


def validate_erasable(info: DiskInfo, physical_disks: set[str], root_disks: set[str]) -> None:
    validate_readable(info, physical_disks)
    if not info.writable:
        raise SafetyError(f"{info.identifier} is not writable")
    if not info.is_removable_or_external:
        raise SafetyError(f"{info.identifier} is not removable/external; refusing it")
    if info.identifier in root_disks:
        raise SafetyError(f"{info.identifier} backs the running system; refusing it")


def disk_info(target: str) -> DiskInfo:
    """Fetch and parse the backend disk description for a target."""
    try:
        return DiskInfo.from_plist(backend.disk_info_plist(target))
    except ValueError as exc:
        raise DiskError(str(exc)) from exc


def physical_disks() -> set[str]:
    """Return whole-disk identifiers reported as physical by the backend."""
    data = backend.physical_list_plist()
    value = data.get("WholeDisks")
    if not isinstance(value, list):
        raise SafetyError("the backend did not return the physical WholeDisks list")
    result: set[str] = set()
    for item in value:
        if isinstance(item, str):
            result.add(item)
    if not result:
        raise SafetyError("the backend reported no physical whole disks")
    return result


def root_backing_disks() -> set[str]:
    """Return the whole disks backing the running root filesystem, fail-closed."""
    result = backend.root_backing_disks()
    if not result:
        raise SafetyError("cannot prove which physical disk backs the running root filesystem")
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


def _format_speed(speed_mbps: float) -> str:
    return f"{speed_mbps:g} Mb/s"


def format_disk(info: DiskInfo) -> str:
    size = format_size(info.total_size)
    detail = info.bus_protocol or info.media_type or "(unknown)"
    if info.transport_speed_mbps is not None:
        detail = f"{detail} {_format_speed(info.transport_speed_mbps)}"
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


def select_targets(disks: Sequence[str], require: Callable[[DiskInfo], None]) -> list[Target]:
    """Resolve arguments or an interactive choice to eligible attached disks.

    Every named disk is validated before any is returned, so a multi-disk
    run never starts work on an earlier disk while a later one is ineligible.
    The interactive picker still selects exactly one disk.
    """
    identifiers: list[str] = []
    if not disks:
        if not sys.stdin.isatty():
            raise DiskError("no disk specified and stdin is not interactive; pass a disk identifier explicitly")
        eligible = [info for info in physical_disk_infos() if refusal(info, require) is None]
        identifiers = [prompt_for_disk(eligible).identifier]
    else:
        seen: set[str] = set()
        for disk in disks:
            try:
                identifier = normalize_disk(disk)
            except ValueError as exc:
                raise DiskError(str(exc)) from exc
            if identifier in seen:
                raise DiskError(f"duplicate disk: {identifier}")
            seen.add(identifier)
            identifiers.append(identifier)
    targets: list[Target] = []
    for identifier in identifiers:
        registry_entry_id = backend.registry_entry_id(identifier)
        info = disk_info(identifier)
        require(info)
        targets.append(Target(info, registry_entry_id))
    return targets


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


def sampled_extents(info: DiskInfo) -> list[tuple[str, Extent]]:
    """Cover about 2% of the device in 20 regions spread across it, tail included.

    Small disks fall back to full-capacity extents, where sampling saves little.
    """
    if info.total_size <= 512 * MIB:
        return full_capacity_extents(info)
    regions = 20
    budget = min(info.total_size // 50, 8 * 1024 * MIB)
    region_size = budget // regions
    region_size -= region_size % MIB
    if region_size <= 0:
        return full_capacity_extents(info)
    stride = info.total_size // regions
    extents: list[tuple[str, Extent]] = []
    for index in range(regions):
        start = info.total_size - region_size if index == regions - 1 else index * stride
        start -= start % MIB
        if start + region_size > info.total_size:
            continue
        extents.append((f"-sample{index + 1}", Extent(start, region_size, MIB)))
    return extents or full_capacity_extents(info)


def scan_tests(info: DiskInfo) -> list[FioTest]:
    return [
        FioTest(f"full-read{suffix}", Direction.READ, extent.block_size, extent=extent)
        for suffix, extent in full_capacity_extents(info)
    ]


def integrity_tests(info: DiskInfo, sampled: bool = False) -> list[FioTest]:
    """Write and verify with a fresh seed, so blocks left by an earlier run fail."""
    seed = secrets.randbits(31)
    prefix = "sampled-integrity" if sampled else "full-integrity"
    extents = sampled_extents(info) if sampled else full_capacity_extents(info)
    return [
        FioTest(
            f"{prefix}{suffix}",
            Direction.WRITE,
            extent.block_size,
            extent=extent,
            verification=Verification.WRITE_THEN_READ,
            seed=seed,
        )
        for suffix, extent in extents
    ]


def verify_only_tests(info: DiskInfo, sampled: bool = False) -> list[FioTest]:
    prefix = "verify-sampled" if sampled else "verify-only"
    extents = sampled_extents(info) if sampled else full_capacity_extents(info)
    return [
        FioTest(
            f"{prefix}{suffix}",
            Direction.WRITE,
            extent.block_size,
            extent=extent,
            verification=Verification.READ_EXISTING,
        )
        for suffix, extent in extents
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


def confirm_shred_target(identifier: str, *, input_fn: Callable[[str], str] = input) -> None:
    expected = f"SHRED {identifier}"
    response = input_fn(f"Type exactly {expected!r} to continue: ")
    if response != expected:
        raise DiskError("confirmation did not match")


def confirm_recovery_target(identifier: str, *, input_fn: Callable[[str], str] = input) -> None:
    expected = f"RECOVER ATA {identifier}"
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
    if info.transport_speed_mbps is not None:
        print(f"link speed: {_format_speed(info.transport_speed_mbps)}")
    if info.transport_path:
        print(f"bus path:   {info.transport_path}")
    if info.transport_version:
        print(f"usb version: {info.transport_version}")
    if info.serial_number:
        print(f"serial:     {info.serial_number}")
    if info.io_scheduler:
        print(f"io sched:   {info.io_scheduler}")
    print(f"capacity:   {format_size(info.total_size)}")
    print(f"block size: {info.block_size} bytes")
    print(f"internal:   {_tri_state_label(info.internal)}")
    print(f"ejectable:  {_tri_state_label(info.ejectable)}")
    print(f"SMART:      {smart}")
    if info.partitions:
        print("partitions:")
        for partition in info.partitions:
            detail = partition.filesystem or "unknown fs"
            mounted = f" mounted at {partition.mountpoint}" if partition.mountpoint else ""
            print(f"  {partition.identifier:<12} {format_size(partition.size)}  {detail}{mounted}")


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
        backend.registry_entry_id(identifier) != expected.registry_entry_id
        or _identity(current) != _identity(expected.info)
    ):
        raise SafetyError(f"{identifier} is no longer the disk that was selected")
    return current


def _entries(value: object, description: str) -> list[Mapping[object, object]]:
    if not isinstance(value, list) or not all(isinstance(item, Mapping) for item in value):
        raise SafetyError(f"the backend returned an unreadable {description} list; cannot prove what is mounted")
    return [item for item in value if isinstance(item, Mapping)]


def mounted_volumes(identifier: str) -> list[str]:
    """Return mounted partitions and APFS volumes stored on a whole disk, fail-closed."""
    disks = _entries(backend.disk_list_plist().get("AllDisksAndPartitions"), "disk")
    if not any(disk.get("DeviceIdentifier") == identifier for disk in disks):
        raise SafetyError(f"the backend did not list {identifier}; cannot prove what is mounted")
    volumes: list[Mapping[object, object]] = []
    for disk in disks:
        if disk.get("DeviceIdentifier") == identifier:
            volumes.append(disk)
            volumes.extend(_entries(disk.get("Partitions", []), "partition"))
        for store in _entries(disk.get("APFSPhysicalStores", []), "APFS store"):
            store_id = store.get("DeviceIdentifier")
            whole = whole_disk_for_identifier(store_id) if isinstance(store_id, str) else None
            if whole is None:
                raise SafetyError("the backend returned an unreadable APFS store; cannot prove what is mounted")
            if whole == identifier:
                volumes.extend(_entries(disk.get("APFSVolumes"), "APFS volume"))
    return [str(volume.get("DeviceIdentifier")) for volume in volumes if volume.get("MountPoint")]


def revalidate_readable(expected: Target) -> None:
    require_readable(_same_disk(expected))


def revalidate_erasable(expected: Target) -> None:
    require_erasable(_same_disk(expected))


def _revalidate_unmounted(expected: Target, require: Callable[[DiskInfo], None]) -> None:
    """Prove the same eligible, unmounted disk before raw access."""
    current = _same_disk(expected)
    require(current)
    if current.mounted is not False:
        raise SafetyError(f"{current.identifier} is not proven unmounted; refusing raw access")
    mounted = mounted_volumes(current.identifier)
    if mounted:
        raise SafetyError(
            f"{current.identifier} has mounted volumes ({', '.join(mounted)}); refusing raw access"
        )


def revalidate_unmounted(expected: Target) -> None:
    _revalidate_unmounted(expected, require_erasable)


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
        returncode = backend.run_privileged(test.argv(fio, raw_device, output))
        elapsed = time.monotonic() - started
        try:
            report = parse_fio_report(output.read_text(errors="replace"))
            failure = workload_failure(test, returncode, report)
        except DiskError as exc:
            failure = f"fio exit {returncode}; {exc}"
    result = TestResult(test.name, elapsed, failure=failure, report=report)
    print(f"\n{format_result(result)}")
    return result


def _stop_keep_awake(process: subprocess.Popen[bytes]) -> None:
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
    keep_awake = backend.start_keep_awake()
    try:
        for test in tests:
            revalidate(target)
            result = run_test(test, fio, target.info.raw_node)
            results.append(result)
            if not result.passed and not keep_going:
                print(f"\nStopping after {test.name} failed; no further workload will start.")
                break
    finally:
        _stop_keep_awake(keep_awake)
    return results


def flush_target(target: Target) -> TestResult:
    revalidate_unmounted(target)
    started = time.monotonic()
    failure = note = None
    try:
        if not backend.flush_device_cache(target.info.raw_node):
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
    entries: Sequence[tuple[Target, Sequence[TestResult]]],
    environment: preflight.PreflightInfo,
) -> None:
    document = {
        "command": command,
        "finished_at": datetime.now(UTC).isoformat(timespec="seconds"),
        "fio_version": environment.fio_version,
        "platform": environment.platform,
        "passed": all(result.passed for _target, results in entries for result in results),
        "disks": [
            {
                "disk": asdict(target.info),
                "passed": all(result.passed for result in results),
                "results": [{**asdict(result), "passed": result.passed} for result in results],
            }
            for target, results in entries
        ],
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


def _finish(target: Target, results: Sequence[TestResult]) -> bool:
    passed = all(result.passed for result in results)
    print(f"\n{' SUMMARY ' + target.info.identifier + ' ':=^72}\n")
    for result in results:
        print(format_result(result))
    print(f"\nOVERALL ({target.info.identifier}): {'PASS' if passed else 'FAIL'}")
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
    for target in select_targets(args.disk, require_readable):
        info = target.info
        print_disk(info)
        reason = refusal(info, require_erasable)
        print(f"qualify:    {'eligible (erases the disk)' if reason is None else reason}")
        print()
    return 0


def _run_read_only(args: argparse.Namespace, command: str, tests: Callable[[DiskInfo], list[FioTest]]) -> int:
    environment = preflight.run_preflight()
    check_report_path(args.report)
    targets = select_targets(args.disk, require_readable)
    entries: list[tuple[Target, list[TestResult]]] = []
    for target in targets:
        print_disk(target.info)
        if args.unmount:
            print("\nREAD ONLY: nothing is written. The disk is unmounted first and left unmounted.")

            def revalidate(current: Target) -> None:
                _revalidate_unmounted(current, require_readable)
        else:
            print("\nREAD ONLY: nothing is written, and mounted volumes stay mounted.")
            revalidate = revalidate_readable
        inhibit = (
            backend.automount_inhibited(target.info.identifier, target.registry_entry_id)
            if args.unmount
            else contextlib.nullcontext()
        )
        with inhibit:
            if args.unmount:
                backend.unmount_disk(target.info.device_node)
            results = execute_suite(target, environment.fio_path, tests(target.info), revalidate, keep_going=True)
        entries.append((target, results))
        _finish(target, results)
    passed = all(result.passed for _target, results in entries for result in results)
    if args.report is not None:
        write_report(args.report, command, entries, environment)
    return 0 if passed else 1


def scan(args: argparse.Namespace) -> int:
    return _run_read_only(args, "scan", scan_tests)


def bench(args: argparse.Namespace) -> int:
    _require_positive_seconds(args.seconds)
    return _run_read_only(args, "bench", lambda _info: read_benchmarks(args.seconds))


def _qualify_one(
    target: Target,
    args: argparse.Namespace,
    environment: preflight.PreflightInfo,
    verify_only: bool,
    sampled: bool = False,
) -> list[TestResult]:
    info = target.info
    print_disk(info)
    if verify_only:
        print("\nVERIFY ONLY: fio will read and check data from a previous qualification.")
    elif sampled:
        print("\nWARNING: THIS WILL OVERWRITE THE SAMPLED REGIONS OF THE DEVICE.")
    else:
        print("\nWARNING: THIS WILL DESTROY ALL DATA ON THE DEVICE.")
    if sampled:
        regions = sampled_extents(info)
        covered = sum(extent.size for _suffix, extent in regions)
        print(
            f"SAMPLED: the integrity pass covers {covered / info.total_size * 100:.1f}% "
            f"of capacity in {len(regions)} regions; this is not a full erase or full verification."
        )
    confirm_target(info.identifier, verify_only=verify_only)
    revalidate_erasable(target)
    with backend.automount_inhibited(info.identifier, target.registry_entry_id):
        backend.unmount_disk(info.device_node)
        if not backend.is_raw_device(info.raw_node):
            raise SafetyError(f"raw device is unavailable: {info.raw_node}")

        if verify_only:
            tests = verify_only_tests(info, sampled=sampled)
        else:
            tests = [
                *read_benchmarks(args.seconds),
                *write_benchmarks(args.seconds),
                *integrity_tests(info, sampled=sampled),
            ]
        results = execute_suite(
            target, environment.fio_path, tests, revalidate_unmounted, keep_going=verify_only
        )
        if not verify_only and all(result.passed for result in results):
            results.append(flush_target(target))

    passed = _finish(target, results)
    if not passed:
        print("Do not trust this disk.")
    print("Performance is not graded. The disk is left unmounted.")
    if passed and not verify_only:
        print("\nTo check that the data survives a power cycle:")
        for line in backend.reinsert_instructions(info):
            if sampled:
                line = line.replace("--verify-only", "--verify-only --sampled")
            print(f"  {line}")
    return results


def qualify(args: argparse.Namespace) -> int:
    verify_only = bool(args.verify_only)
    sampled = bool(args.sampled)
    _require_positive_seconds(args.seconds)
    environment = preflight.run_preflight()
    check_report_path(args.report)
    targets = select_targets(args.disk, require_erasable)
    entries: list[tuple[Target, list[TestResult]]] = []
    for target in targets:
        results = _qualify_one(target, args, environment, verify_only, sampled=sampled)
        entries.append((target, results))
    passed = all(result.passed for _target, results in entries for result in results)
    if args.report is not None:
        command = "qualify"
        if verify_only:
            command += " --verify-only"
        if sampled:
            command += " --sampled"
        write_report(args.report, command, entries, environment)
    return 0 if passed else 1


def shred(args: argparse.Namespace) -> int:
    preflight.check_platform()
    if args.multi_pass:
        raise DiskError("multi-pass shredding is not implemented; no disk was changed")
    if args.crypto_erase:
        raise DiskError("cryptographic erase is not implemented; no disk was changed")
    targets = select_targets(args.disk, require_erasable)
    failed = False
    for target in targets:
        info = target.info
        print_disk(info)
        if args.recover:
            print("\nRecovery clears toolbox's temporary ATA password. It does not confirm an interrupted erase completed.")
            confirm_recovery_target(info.identifier)
            mode = ShredMode.RECOVER
        elif args.overwrite:
            print(
                "\nSHRED: one host zero-overwrite pass, then a complete read-back verification. "
                "This can take hours on a large disk and cannot clear hidden or remapped sectors."
            )
            confirm_shred_target(info.identifier)
            mode = ShredMode.OVERWRITE
        elif args.ata:
            probe = [
                sys.executable,
                "-I",
                "-m",
                "tool.disk.shred_worker",
                info.identifier,
                str(target.registry_entry_id),
                info.raw_node,
                str(info.total_size),
                str(info.block_size),
                ShredMode.PROBE.value,
            ]
            if backend.run_privileged(probe) != 0:
                print("No erase command was issued. Use --overwrite only if the slower host write is acceptable.")
                failed = True
                continue
            print(
                "\nSHRED: run the drive's ATA Enhanced Security Erase. The device controls the erase; "
                "an interrupted run may leave its temporary ATA password active."
            )
            confirm_shred_target(info.identifier)
            mode = ShredMode.ERASE
        else:
            print(
                "\nNAIVE SHRED destroys partition maps and overwrites disk and partition edges "
                "plus scattered regions with random bytes. Data remains recoverable. "
                "Use --overwrite for a full verified zero pass or --ata for firmware erase."
            )
            confirm_shred_target(info.identifier)
            mode = ShredMode.NAIVE
        revalidate_erasable(target)
        with backend.automount_inhibited(info.identifier, target.registry_entry_id):
            backend.unmount_disk(info.device_node)
            revalidate_unmounted(target)
            if not backend.is_raw_device(info.raw_node):
                raise SafetyError(f"raw device is unavailable: {info.raw_node}")
            worker = [
                sys.executable,
                "-I",
                "-m",
                "tool.disk.shred_worker",
                info.identifier,
                str(target.registry_entry_id),
                info.raw_node,
                str(info.total_size),
                str(info.block_size),
                mode.value,
            ]
            status = backend.run_privileged(worker)
        print("The disk is left unmounted.")
        if status != 0:
            print("The requested disk erase action did not finish successfully; do not trust this disk.", file=sys.stderr)
            failed = True
    return 1 if failed else 0


def run(args: argparse.Namespace) -> int:
    commands: dict[str | None, Callable[[argparse.Namespace], int]] = {
        None: list_disks,
        "info": show_info,
        "scan": scan,
        "bench": bench,
        "qualify": qualify,
        "shred": shred,
    }
    return commands[args.disk_command](args)
