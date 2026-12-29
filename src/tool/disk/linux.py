"""Linux execution layer for ``tool disk``.

The counterpart to :mod:`tool.disk.macos`: every Linux specificity lives
here (sysfs and ``/proc/mounts`` reads, ``sudo``/``doas`` privilege handling,
block-device cache flushing, idle-sleep inhibition). The public helpers
mirror the macOS backend's shapes so :mod:`tool.disk.core` stays
platform-neutral: disk descriptions are returned as dictionaries with the
same keys ``DiskInfo.from_plist`` consumes.
"""

from __future__ import annotations

import contextlib
import errno
import os
import re
import shutil
import subprocess
import sys
from collections.abc import Generator, Sequence
from pathlib import Path

from tool.disk import ata
from tool.disk.errors import DiskError

SYS_BLOCK = Path("/sys/block")
PROC_MOUNTS = Path("/proc/mounts")
USB_DEVICES = Path("/sys/bus/usb/devices")
AUTOMOUNT_INHIBIT_DIR = Path("/run/tool-disk-automount-inhibit")

_WHOLE_RE = re.compile(r"^(?:sd[a-z]+|vd[a-z]+|xvd[a-z]+|nvme\d+n\d+|mmcblk\d+)$")
_PARTITION_SUFFIX_RE = re.compile(r"^(?:\d+|p\d+)$")
_FLUSH_UNSUPPORTED = frozenset({errno.ENOTTY, errno.ENOTSUP, errno.EOPNOTSUPP, errno.ENOSYS})

# BLKFLSBUF from <linux/fs.h>.
_FLUSH_SCRIPT = """
import fcntl, os, sys
try:
    fcntl.ioctl(os.open(sys.argv[1], os.O_RDWR), 0x1261)
except OSError as exc:
    sys.exit(exc.errno)
"""


def is_linux() -> bool:
    """Return True only on Linux."""
    return sys.platform.startswith("linux")


def _is_whole_disk_name(name: str) -> bool:
    return _WHOLE_RE.fullmatch(name) is not None


def _whole_disk_for_partition(name: str) -> str | None:
    for prefix_re in (
        r"(sd[a-z]+|vd[a-z]+|xvd[a-z]+)\d+",
        r"(nvme\d+n\d+|mmcblk\d+)p\d+",
    ):
        match = re.fullmatch(prefix_re, name)
        if match:
            group = match.group(1)
            assert isinstance(group, str)
            return group
    return None


def _read_text(path: Path) -> str | None:
    try:
        return path.read_text()
    except OSError:
        return None


def _read_int(path: Path) -> int | None:
    text = _read_text(path)
    if text is None:
        return None
    try:
        return int(text.strip())
    except ValueError:
        return None


def _unescape_mount(field: str) -> str:
    return re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), field)


def parse_mounts(text: str) -> list[tuple[str, str]]:
    """Return (source, mountpoint) pairs from ``/proc/mounts`` content."""
    pairs: list[tuple[str, str]] = []
    for line in text.splitlines():
        fields = line.split()
        if len(fields) >= 2:
            pairs.append((_unescape_mount(fields[0]), _unescape_mount(fields[1])))
    return pairs


def _mounts(block_root: Path, mounts: Sequence[tuple[str, str]] | None) -> list[tuple[str, str]]:
    if mounts is not None:
        return list(mounts)
    text = _read_text(PROC_MOUNTS)
    return parse_mounts(text) if text is not None else []


def _mountpoint_for(source: str, mounts: Sequence[tuple[str, str]]) -> str | None:
    for candidate, mountpoint in mounts:
        if candidate == source:
            return mountpoint
    return None


def _is_mounted(identifier: str, mounts: Sequence[tuple[str, str]]) -> bool:
    device = f"/dev/{identifier}"
    return any(
        source == device or _whole_disk_for_partition(source.removeprefix("/dev/")) == identifier
        for source, _mountpoint in mounts
        if source.startswith("/dev/")
    )


def physical_disk_names(block_root: Path = SYS_BLOCK) -> list[str]:
    """Return whole-disk names present under sysfs block devices."""
    try:
        names = sorted(entry.name for entry in block_root.iterdir())
    except OSError as exc:
        raise DiskError(f"could not list block devices under {block_root}") from exc
    return [name for name in names if _is_whole_disk_name(name)]


# Linux reports sysfs start and size in 512-byte sectors even on 4Kn disks.
SECTOR_BYTES = 512


def partition_ranges(identifier: str, block_root: Path = SYS_BLOCK) -> list[tuple[int, int]]:
    """Return partition offsets and lengths in bytes."""
    ranges = []
    for name in partition_names(identifier, block_root):
        base = block_root / identifier / name
        start = _read_int(base / "start")
        size = _read_int(base / "size")
        if start is None or size is None:
            raise DiskError(f"cannot determine partition geometry for {name}")
        ranges.append((start * SECTOR_BYTES, size * SECTOR_BYTES))
    return ranges


def partition_names(identifier: str, block_root: Path = SYS_BLOCK) -> list[str]:
    """Return partition names belonging to a whole disk."""
    directory = block_root / identifier
    try:
        entries = sorted(entry.name for entry in directory.iterdir())
    except OSError:
        return []
    result: list[str] = []
    for name in entries:
        suffix = name.removeprefix(identifier)
        if suffix != name and _PARTITION_SUFFIX_RE.fullmatch(suffix) and (directory / name / "partition").is_file():
            result.append(name)
    return result


def _transport(identifier: str, block_root: Path) -> tuple[str, bool | None]:
    if identifier.startswith("nvme"):
        return "NVMe", True
    if identifier.startswith("mmcblk"):
        return "MMC", True
    device = block_root / identifier / "device"
    try:
        resolved = str(device.resolve())
    except OSError:
        resolved = ""
    if "/usb" in resolved:
        return "USB", False
    if "/ata" in resolved or "ahci" in resolved or "sata" in resolved:
        return "SATA", True
    if identifier.startswith(("vd", "xvd")):
        return "virtio", True
    return "", None


_USB_SEGMENT_RE = re.compile(r"\d+-\d+(?:\.\d+)*")


def _usb_link(
    identifier: str, block_root: Path, usb_devices: Path
) -> tuple[float | None, str, str, str]:
    """Return negotiated USB link speed, bus path, serial, and USB version.

    The path names the root bus, each hub above the device, and the device's
    port on its parent hub, for example ``usb1 / 1-1 USB 2.0 Hub / port 2``.
    """
    try:
        resolved = (block_root / identifier / "device").resolve()
    except OSError:
        return None, "", "", ""
    parts = resolved.parts
    bus_index = next((i for i, part in enumerate(parts) if re.fullmatch(r"usb\d+", part)), None)
    if bus_index is None:
        return None, "", "", ""
    segments: list[str] = []
    for part in parts[bus_index + 1 :]:
        if _USB_SEGMENT_RE.fullmatch(part):
            segments.append(part)
        elif segments:
            break
    if not segments:
        return None, parts[bus_index], "", ""
    device_segment = segments[-1]
    speed: float | None = None
    speed_text = _read_text(usb_devices / device_segment / "speed")
    if speed_text is not None:
        try:
            speed = float(speed_text.strip())
        except ValueError:
            speed = None
    port_text = device_segment.rsplit(".", 1)[-1].rsplit("-", 1)[-1]
    try:
        port = int(port_text)
    except ValueError:
        port_text = ""
        port = 0
    labels = [parts[bus_index]]
    for segment in segments[:-1]:
        label = segment
        product = (_read_text(usb_devices / segment / "product") or "").strip()
        vendor = (_read_text(usb_devices / segment / "idVendor") or "").strip()
        product_id = (_read_text(usb_devices / segment / "idProduct") or "").strip()
        if product:
            label = f"{segment} {product}"
            if vendor and product_id:
                label = f"{label} ({vendor}:{product_id})"
        labels.append(label)
    labels.append(f"port {port}" if port_text else device_segment)
    serial = (_read_text(usb_devices / device_segment / "serial") or "").strip()
    version = (_read_text(usb_devices / device_segment / "version") or "").strip()
    return speed, " / ".join(labels), serial, version


def _io_scheduler(base: Path) -> str:
    text = _read_text(base / "queue" / "scheduler")
    if text is None:
        return ""
    for token in text.split():
        if token.startswith("[") and token.endswith("]"):
            return token[1:-1]
    return text.strip()


def _mounted_filesystem(device: str) -> str:
    text = _read_text(PROC_MOUNTS)
    if text is None:
        return ""
    for line in text.splitlines():
        fields = line.split()
        if len(fields) >= 3 and _unescape_mount(fields[0]) == device:
            return fields[2]
    return ""


def _media_name(identifier: str, block_root: Path) -> str:
    device = block_root / identifier / "device"
    vendor = (_read_text(device / "vendor") or "").strip()
    model = (_read_text(device / "model") or "").strip()
    if model:
        return f"{vendor} {model}".strip()
    name = (_read_text(device / "name") or "").strip()
    return name or vendor


def _smart_status(identifier: str) -> str:
    try:
        result = ata.with_device(f"/dev/{identifier}", ata.smart_status, writable=False)
    except (OSError, ata.AtaError):
        return ""
    return result or ""


def disk_info_from_sysfs(
    identifier: str,
    block_root: Path = SYS_BLOCK,
    mounts: Sequence[tuple[str, str]] | None = None,
    smart_status: str | None = None,
    usb_devices: Path = USB_DEVICES,
) -> dict[str, object]:
    """Build the disk description dictionary for one whole disk from sysfs."""
    if not _is_whole_disk_name(identifier):
        raise DiskError(f"not a whole Linux disk identifier: {identifier}")
    base = block_root / identifier
    if not base.is_dir():
        raise DiskError(f"{identifier} is not attached")
    sectors = _read_int(base / "size")
    logical_block = _read_int(base / "queue" / "logical_block_size")
    if sectors is None or logical_block is None or sectors <= 0 or logical_block <= 0:
        raise DiskError(f"could not determine the geometry of {identifier}")
    removable = _read_int(base / "removable")
    read_only = _read_int(base / "ro")
    transport, internal = _transport(identifier, block_root)
    rotational = _read_int(base / "queue" / "rotational")
    solid_state: bool | None = None
    if transport != "USB" and rotational in (0, 1):
        solid_state = rotational == 0
    removable_flag = None if removable is None else removable == 1
    writable = read_only == 0
    pairs = _mounts(block_root, mounts)
    if transport == "USB":
        link_speed, link_path, link_serial, link_version = _usb_link(identifier, block_root, usb_devices)
    else:
        link_speed, link_path, link_serial, link_version = None, "", "", ""
    serial_number = link_serial or (_read_text(base / "device" / "serial") or "").strip()
    partition_entries: list[dict[str, object]] = []
    for name in partition_names(identifier, block_root):
        partition_sectors = _read_int(base / name / "size") or 0
        mountpoint = _mountpoint_for(f"/dev/{name}", pairs) or ""
        partition_entries.append(
            {
                "DeviceIdentifier": name,
                "Size": partition_sectors * SECTOR_BYTES,
                "MountPoint": mountpoint,
                "FilesystemType": _mounted_filesystem(f"/dev/{name}") if mountpoint and mounts is None else "",
            }
        )
    return {
        "DeviceIdentifier": identifier,
        "DeviceNode": f"/dev/{identifier}",
        "RawNode": f"/dev/{identifier}",
        "WholeDisk": True,
        "Writable": writable,
        "WritableMedia": writable,
        "Internal": internal,
        "Ejectable": removable_flag,
        "Removable": removable_flag,
        "RemovableMedia": removable_flag,
        "RemovableMediaOrExternalDevice": None if internal is None else not internal,
        "Mounted": _is_mounted(identifier, pairs),
        "BusProtocol": transport,
        "MediaName": _media_name(identifier, block_root),
        "MediaType": transport,
        "TotalSize": sectors * SECTOR_BYTES,
        "DeviceBlockSize": logical_block,
        "SolidState": solid_state,
        "SMARTStatus": _smart_status(identifier) if smart_status is None else smart_status,
        "TransportSpeedMbps": link_speed,
        "TransportPath": link_path,
        "SerialNumber": serial_number,
        "TransportVersion": link_version,
        "IOScheduler": _io_scheduler(base),
        "Partitions": partition_entries,
    }


def disk_info_plist(target: str) -> dict[str, object]:
    """Return the disk description dictionary for a whole disk identifier."""
    return disk_info_from_sysfs(target)


def physical_list_plist() -> dict[str, object]:
    """Return the whole-disk list in the shape ``physical_disks`` consumes."""
    return {"WholeDisks": physical_disk_names()}


def disk_list_plist() -> dict[str, object]:
    """Return every whole disk and its partitions with mountpoints, core-shaped."""
    pairs = _mounts(SYS_BLOCK, None)
    entries: list[dict[str, object]] = []
    for identifier in physical_disk_names():
        partitions: list[dict[str, object]] = []
        for partition in partition_names(identifier):
            entry: dict[str, object] = {"DeviceIdentifier": partition}
            mountpoint = _mountpoint_for(f"/dev/{partition}", pairs)
            if mountpoint is not None:
                entry["MountPoint"] = mountpoint
            partitions.append(entry)
        whole: dict[str, object] = {"DeviceIdentifier": identifier, "Partitions": partitions}
        mountpoint = _mountpoint_for(f"/dev/{identifier}", pairs)
        if mountpoint is not None:
            whole["MountPoint"] = mountpoint
        entries.append(whole)
    return {"AllDisksAndPartitions": entries}


def root_backing_disks(mounts_text: str | None = None) -> set[str]:
    """Return the whole disk backing ``/`` from mount table content, fail-closed."""
    if mounts_text is None:
        mounts_text = _read_text(PROC_MOUNTS) or ""
    for source, mountpoint in parse_mounts(mounts_text):
        if mountpoint == "/":
            if not source.startswith("/dev/"):
                return set()
            name = source.removeprefix("/dev/")
            if _is_whole_disk_name(name):
                return {name}
            whole = _whole_disk_for_partition(name)
            return {whole} if whole is not None else set()
    return set()


def registry_entry_id(identifier: str, block_root: Path = SYS_BLOCK) -> int:
    """Return a per-attachment identity for a whole disk from sysfs ``diskseq``."""
    if not _is_whole_disk_name(identifier):
        raise DiskError(f"not a whole Linux disk identifier: {identifier}")
    base = block_root / identifier
    diskseq = _read_int(base / "diskseq")
    if diskseq is not None:
        return diskseq
    dev = _read_text(base / "dev")
    if dev is not None:
        parts = dev.strip().split(":")
        if len(parts) == 2:
            try:
                return int(parts[0]) * 1_000_000 + int(parts[1])
            except ValueError:
                pass
    raise DiskError(f"could not determine the attachment identity of {identifier}")


def _validated_prefix() -> list[str]:
    """Return the working privilege prefix, probing sudo then doas."""
    if os.geteuid() == 0:
        return []
    sudo = shutil.which("sudo")
    if sudo is not None:
        try:
            if subprocess.run([sudo, "-v"], check=False, capture_output=True).returncode == 0:
                return [sudo, "-n"]
            if subprocess.run([sudo, "-n", "true"], check=False, capture_output=True).returncode == 0:
                return [sudo, "-n"]
        except OSError:
            pass
    doas = shutil.which("doas")
    if doas is not None:
        try:
            if subprocess.run([doas, "-n", "true"], check=False, capture_output=True).returncode == 0:
                return [doas]
        except OSError:
            pass
    raise DiskError(
        "root privileges are required and could not be validated; run as root or configure sudo or passwordless doas"
    )


def _privilege_prefix() -> list[str]:
    return _validated_prefix()


def validate_privileges() -> None:
    """Prove privileged execution is available, failing closed on denial."""
    _validated_prefix()


def run_privileged(argv: Sequence[str]) -> int:
    """Run a command with root privileges and return its status once it has exited.

    On Ctrl-C the child gets the terminal's SIGINT too, so wait for it rather
    than killing a privileged process that may still be writing.
    """
    prefix = _validated_prefix()
    try:
        process = subprocess.Popen([*prefix, *argv])
    except OSError as exc:
        raise DiskError(f"could not execute {argv[0]}") from exc
    try:
        return process.wait()
    except KeyboardInterrupt:
        process.wait()
        raise


def unmount_disk(device_node: str) -> None:
    """Unmount every mounted filesystem whose source belongs to the device."""
    identifier = os.path.basename(device_node)
    targets = [
        mountpoint
        for source, mountpoint in _mounts(SYS_BLOCK, None)
        if source == device_node
        or (source.startswith("/dev/") and _whole_disk_for_partition(source.removeprefix("/dev/")) == identifier)
    ]
    for mountpoint in targets:
        if run_privileged(["umount", mountpoint]) != 0:
            raise DiskError(f"could not unmount {mountpoint}")


@contextlib.contextmanager
def automount_inhibited(identifier: str, attachment_id: int) -> Generator[None]:
    """Keep hotplug automounters from remounting this disk under raw access."""
    marker = AUTOMOUNT_INHIBIT_DIR / str(os.getpid())
    if run_privileged(["mkdir", "-p", str(AUTOMOUNT_INHIBIT_DIR)]) != 0 or run_privileged(["touch", str(marker)]) != 0:
        raise DiskError(f"could not inhibit automounting with {marker}")
    try:
        marker_contents = f"D:{attachment_id}\nN:{identifier}\n"
        marker_write = [
            sys.executable,
            "-I",
            "-c",
            "from pathlib import Path; import sys; Path(sys.argv[1]).write_text(sys.argv[2])",
            str(marker),
            marker_contents,
        ]
        if run_privileged(marker_write) != 0:
            raise DiskError(f"could not write automount inhibit marker {marker}")
        yield
    finally:
        if run_privileged(["rm", "-f", str(marker)]) != 0:
            raise DiskError(f"could not remove automount inhibit marker {marker}")


def flush_device_cache(raw_node: str) -> bool:
    """Flush a block device's buffers; return False when the device has no such command."""
    returncode = run_privileged([sys.executable, "-I", "-c", _FLUSH_SCRIPT, raw_node])
    if returncode in _FLUSH_UNSUPPORTED:
        return False
    if returncode != 0:
        raise DiskError(f"could not flush {raw_node} (status {returncode})")
    return True


def start_keep_awake() -> subprocess.Popen[bytes]:
    """Prevent idle sleep for the lifetime of the returned process."""
    inhibit = shutil.which("systemd-inhibit")
    if inhibit is not None:
        argv = [inhibit, "--what=idle", "--who=tool-disk", "--why=tool disk I/O", "sleep", "infinity"]
    else:
        argv = ["sleep", "infinity"]
    try:
        return subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError as exc:
        raise DiskError("could not start sleep inhibition") from exc


def is_raw_device(path: str) -> bool:
    """Return True when the path is the Linux block device node fio opens."""
    return Path(path).is_block_device()


def reinsert_instructions(info: object) -> list[str]:
    """Lines telling the user how to power-cycle and re-verify the disk."""
    identifier = getattr(info, "identifier", "")
    return [
        "physically remove and reinsert the disk; find its new identifier (uv run tool disk); then:",
        f"  tool disk qualify --verify-only {identifier}",
    ]
