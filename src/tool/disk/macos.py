"""macOS-only execution layer for ``tool disk``.

Every macOS specificity in the codebase lives here: the ``diskutil``,
``ioreg``, ``sudo`` and ``caffeinate`` paths plus each subprocess that touches them.
Importing this module is side-effect free; every public helper calls
:func:`require_macos` first so non-Darwin runtimes fail closed with
:class:`~tool.disk.errors.UnsupportedPlatformError` instead of shelling out to
binaries that do not exist there.
"""

from __future__ import annotations

import contextlib
import errno
import os
import plistlib
import re
import shlex
import subprocess
import sys
from collections.abc import Generator, Mapping, Sequence
from pathlib import Path
from xml.parsers.expat import ExpatError

from tool.disk.errors import DiskError, UnsupportedPlatformError

DISKUTIL = "/usr/sbin/diskutil"
SUDO = "/usr/bin/sudo"
CAFFEINATE = "/usr/bin/caffeinate"
IOREG = "/usr/sbin/ioreg"

# fio flushes with F_FULLFSYNC, which macOS raw disk nodes reject with ENOTTY.
# 0x20006416 is DKIOCSYNCHRONIZECACHE from <sys/disk.h>.
_FLUSH_SCRIPT = """
import fcntl, os, sys
try:
    fcntl.ioctl(os.open(sys.argv[1], os.O_RDWR), 0x20006416)
except OSError as exc:
    sys.exit(exc.errno)
"""
_FLUSH_UNSUPPORTED = frozenset({errno.ENOTTY, errno.ENOTSUP, errno.EOPNOTSUPP})


def is_macos() -> bool:
    """Return True only on Darwin."""
    return sys.platform == "darwin"


def require_macos(action: str) -> None:
    """Fail closed unless running on macOS."""
    if not is_macos():
        raise UnsupportedPlatformError(f"{action} requires macOS (found {sys.platform})")


def _load_plist(argv: Sequence[str]) -> object:
    """Run a plist-emitting command and parse its stdout."""
    command = shlex.join(list(argv))
    require_macos(f"command: {command}")
    try:
        process = subprocess.run(
            list(argv),
            check=True,
            capture_output=True,
        )
        return plistlib.loads(process.stdout)
    except OSError as exc:
        raise DiskError(f"could not run: {command}") from exc
    except subprocess.CalledProcessError as exc:
        stderr = exc.stderr.decode(errors="replace").strip() if exc.stderr else ""
        detail = f": {stderr}" if stderr else ""
        raise DiskError(f"command failed: {command}{detail}") from exc
    except (plistlib.InvalidFileException, ExpatError, ValueError) as exc:
        raise DiskError(f"invalid plist returned by: {command}") from exc


def plist_command(argv: Sequence[str]) -> dict[str, object]:
    """Run a command that emits a plist dictionary."""
    value = _load_plist(argv)
    if not isinstance(value, dict):
        raise DiskError(f"unexpected plist returned by: {shlex.join(list(argv))}")
    return {str(key): val for key, val in value.items()}


def disk_info_plist(target: str) -> dict[str, object]:
    """Return the raw ``diskutil info`` plist for a disk identifier."""
    return plist_command([DISKUTIL, "info", "-plist", target])


def physical_list_plist() -> dict[str, object]:
    """Return the raw ``diskutil list physical`` plist."""
    return plist_command([DISKUTIL, "list", "-plist", "physical"])


def disk_list_plist() -> dict[str, object]:
    """Return the raw ``diskutil list`` plist for every disk, synthesized APFS disks included."""
    return plist_command([DISKUTIL, "list", "-plist"])


def partition_ranges(identifier: str) -> list[tuple[int, int]]:
    """Return direct IOMedia partition offsets and lengths in bytes."""
    entries = _load_plist([IOREG, "-a", "-r", "-c", "IOMedia", "-d", "1"])
    if not isinstance(entries, list):
        raise DiskError("invalid IOMedia list")
    ranges = []
    for entry in entries:
        if not isinstance(entry, Mapping):
            continue
        name = entry.get("BSD Name")
        if not isinstance(name, str) or not re.fullmatch(rf"{re.escape(identifier)}s\d+", name):
            continue
        start, size = entry.get("Base"), entry.get("Size")
        if not isinstance(start, int) or not isinstance(size, int):
            raise DiskError(f"cannot determine partition geometry for {name}")
        ranges.append((start, size))
    return ranges


def registry_entry_id(identifier: str) -> int:
    """Return the I/O Registry ID of a whole disk; every attachment gets a new one."""
    entries = _load_plist([IOREG, "-a", "-r", "-c", "IOMedia", "-d", "1"])
    matches = [
        entry.get("IORegistryEntryID")
        for entry in (entries if isinstance(entries, list) else [])
        if isinstance(entry, Mapping) and entry.get("BSD Name") == identifier and entry.get("Whole") is True
    ]
    if len(matches) != 1 or not isinstance(matches[0], int):
        raise DiskError(f"could not determine the I/O Registry identity of {identifier}")
    return matches[0]


def root_info_plist() -> dict[str, object]:
    """Return the raw ``diskutil info`` plist for the boot volume."""
    return plist_command([DISKUTIL, "info", "-plist", "/"])


def apfs_list_plist() -> dict[str, object]:
    """Return the raw ``diskutil apfs list`` plist."""
    return plist_command([DISKUTIL, "apfs", "list", "-plist"])


def _whole_disk_for_apfs_identifier(identifier: str) -> str | None:
    match = re.fullmatch(r"(disk\d+)(?:s\d+)*", identifier)
    if match is None:
        return None
    group = match.group(1)
    assert isinstance(group, str)
    return group


def root_backing_disks_from_plists(
    root_info: Mapping[str, object],
    apfs_info: Mapping[str, object] | None,
) -> set[str]:
    """Resolve the physical whole disks backing the macOS root from diskutil plists."""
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
                whole = _whole_disk_for_apfs_identifier(identifier) if isinstance(identifier, str) else None
                if whole is None:
                    return set()
                result.add(whole)
            return result
        return set()

    if isinstance(parent, str):
        whole = _whole_disk_for_apfs_identifier(parent)
        return {whole} if whole is not None else set()
    if isinstance(root_id, str):
        whole = _whole_disk_for_apfs_identifier(root_id)
        return {whole} if whole is not None else set()
    return set()


def root_backing_disks() -> set[str]:
    """Return the whole disks backing the running macOS root, fail-closed."""
    root = root_info_plist()
    apfs: dict[str, object] | None = None
    if isinstance(root.get("APFSContainerReference"), str):
        apfs = apfs_list_plist()
    return root_backing_disks_from_plists(root, apfs)


def validate_sudo() -> None:
    """Refresh cached sudo credentials, failing closed on denial."""
    require_macos("sudo authentication")
    try:
        returncode = subprocess.run([SUDO, "-v"], check=False).returncode
    except OSError as exc:
        raise DiskError("could not execute sudo") from exc
    if returncode != 0:
        raise DiskError("sudo authentication failed")


def sudo_prefix() -> list[str]:
    """Return the ``sudo`` argv prefix for privileged raw-device I/O."""
    require_macos("sudo raw-device I/O")
    return [SUDO, "-n"]


def run_privileged(argv: Sequence[str]) -> int:
    """Run a command under sudo and return its status only once it has exited.

    On Ctrl-C the child gets the terminal's SIGINT too. subprocess.run would try to
    kill it after 0.25s, which fails for a root process that may still be writing.
    """
    require_macos("sudo raw-device I/O")
    validate_sudo()
    try:
        process = subprocess.Popen([*sudo_prefix(), *argv])
    except OSError as exc:
        raise DiskError(f"could not execute {argv[0]}") from exc
    try:
        return process.wait()
    except KeyboardInterrupt:
        process.wait()
        raise


def unmount_disk(device_node: str) -> None:
    """Unmount every volume on a device node via ``diskutil unmountDisk``."""
    require_macos(f"unmount {device_node}")
    validate_sudo()
    try:
        returncode = subprocess.run([SUDO, "-n", DISKUTIL, "unmountDisk", device_node], check=False).returncode
    except OSError as exc:
        raise DiskError("could not execute diskutil unmountDisk") from exc
    if returncode != 0:
        raise DiskError(f"could not unmount {device_node}")


@contextlib.contextmanager
def automount_inhibited(_identifier: str, _attachment_id: int) -> Generator[None]:
    """No hotplug automounter races raw access on macOS."""
    yield


def flush_device_cache(raw_node: str) -> bool:
    """Flush a raw disk's write cache; return False when the device has no such command."""
    returncode = run_privileged([sys.executable, "-I", "-c", _FLUSH_SCRIPT, raw_node])
    if returncode in _FLUSH_UNSUPPORTED:
        return False
    if returncode != 0:
        raise DiskError(f"could not flush {raw_node} (status {returncode})")
    return True


def is_raw_device(path: str) -> bool:
    """Return True when the path is the macOS raw character device node fio opens."""
    return Path(path).is_char_device()


def reinsert_instructions(info: object) -> list[str]:
    """Lines telling the user how to power-cycle and re-verify the disk."""
    device_node = getattr(info, "device_node", "")
    identifier = getattr(info, "identifier", "")
    return [
        f"diskutil eject {device_node}",
        "physically remove and reinsert the disk; find its new diskN; then:",
        f"  tool disk qualify --verify-only {identifier}",
    ]


def start_keep_awake() -> subprocess.Popen[bytes]:
    """Prevent idle sleep for the lifetime of the returned process."""
    return start_caffeinate()


def start_caffeinate() -> subprocess.Popen[bytes]:
    """Prevent idle sleep for the lifetime of the returned process."""
    require_macos("caffeinate")
    try:
        return subprocess.Popen(
            [CAFFEINATE, "-im", "-w", str(os.getpid())],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except OSError as exc:
        raise DiskError("could not start caffeinate") from exc
