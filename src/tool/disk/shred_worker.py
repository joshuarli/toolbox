"""Perform one verified zero-overwrite pass on a raw disk as a privileged worker."""

from __future__ import annotations

import errno
import os
import sys
import time
from collections.abc import Callable, Sequence

CHUNK_BYTES = 8 * 1024 * 1024
REVALIDATE_BYTES = 1024 * 1024 * 1024
MAX_FAILURES = 8


class Failures:
    def __init__(self, label: str) -> None:
        self.label = label
        self.count = 0
        self.samples = 0

    def add(self, offset: int, detail: str) -> None:
        self.count += 1
        if self.samples < MAX_FAILURES:
            print(f"ERROR: {self.label} at byte {offset}: {detail}", file=sys.stderr, flush=True)
            self.samples += 1


def _write_all(fd: int, zeros: memoryview, offset: int) -> None:
    written = 0
    while written < len(zeros):
        count = os.pwrite(fd, zeros[written:], offset + written)
        if count <= 0:
            raise OSError(errno.EIO, "zero-length write")
        written += count


def _progress(label: str, completed: int, total: int) -> None:
    print(f"\r{label}: {completed / total:5.1%}", end="", flush=True)
    if completed == total:
        print(flush=True)


def _run_pass(
    fd: int,
    *,
    total_bytes: int,
    block_size: int,
    label: str,
    revalidate: Callable[[], None],
    verify: bool,
) -> Failures:
    chunk_size = max(block_size, CHUNK_BYTES - CHUNK_BYTES % block_size)
    zeros = memoryview(bytes(chunk_size))
    failures = Failures(label)
    next_revalidation = REVALIDATE_BYTES
    next_progress = max(chunk_size, total_bytes // 100)
    started = time.monotonic()
    for offset in range(0, total_bytes, chunk_size):
        if offset >= next_revalidation:
            revalidate()
            next_revalidation = offset + REVALIDATE_BYTES
        length = min(chunk_size, total_bytes - offset)
        if verify:
            try:
                data = os.pread(fd, length, offset)
                if len(data) != length:
                    failures.add(offset, f"short read ({len(data)} of {length} bytes)")
                elif any(data):
                    first_nonzero = next(index for index, value in enumerate(data) if value)
                    failures.add(offset + first_nonzero, "read-back contains nonzero data")
            except OSError as exc:
                failures.add(offset, f"{exc.strerror or exc}")
        else:
            try:
                _write_all(fd, zeros[:length], offset)
            except OSError as exc:
                if exc.errno in {errno.EBADF, errno.ENODEV, errno.ENXIO}:
                    raise
                failures.add(offset, f"{exc.strerror or exc}")
        completed = offset + length
        if completed >= next_progress or completed == total_bytes:
            _progress(label, completed, total_bytes)
            next_progress = min(total_bytes, completed + max(chunk_size, total_bytes // 100))
    print(f"{label} completed in {time.monotonic() - started:.1f}s; errors={failures.count}")
    return failures


def _revalidator(
    identifier: str,
    attachment_id: int,
    raw_node: str,
    size: int,
    block_size: int,
) -> Callable[[], None]:
    from tool.disk import core

    def check() -> None:
        info = core.disk_info(identifier)
        if info.raw_node != raw_node or info.total_size != size or info.block_size != block_size:
            raise core.SafetyError(f"{identifier} changed geometry or raw device during shredding")
        core.revalidate_unmounted(core.Target(info, attachment_id))

    return check


def _ata_probe(raw_node: str) -> int:
    from tool.disk import ata

    try:
        def report(fd: int) -> str | None:
            identity = ata.probe_enhanced_erase(fd)
            print(f"ATA Enhanced Security Erase supported by {identity.model or 'the device'}.")
            estimate = identity.enhanced_erase_minutes
            print(f"Drive-reported estimate: {estimate} minutes." if estimate is not None else "Drive-reported estimate: unavailable.")
            return None

        ata.with_device(raw_node, report, writable=False)
    except (OSError, ata.AtaError) as exc:
        print(f"ERROR: fast device erase is unavailable: {exc}", file=sys.stderr)
        return 2
    return 0


def _ata_action(raw_node: str, mode: str) -> int:
    from tool.disk import ata

    try:
        if mode == "erase":
            ata.with_device(raw_node, lambda fd: ata.enhanced_erase(fd, print), writable=True)
            print("DEVICE ERASE COMPLETE: ATA Enhanced Security Erase finished.")
        elif mode == "recover":
            ata.with_device(raw_node, lambda fd: ata.recover_enhanced_erase(fd, print), writable=True)
        else:
            raise ValueError(f"unsupported ATA action: {mode}")
    except KeyboardInterrupt:
        print("ERROR: device erase was interrupted; after reconnecting, use disk shred --recover only if this toolbox erase started.", file=sys.stderr)
        return 130
    except (OSError, ata.AtaError) as exc:
        print(f"ERROR: device erase failed: {exc}", file=sys.stderr)
        return 2
    return 0


def run(
    identifier: str,
    attachment_text: str,
    raw_node: str,
    size_text: str,
    block_size_text: str,
    mode: str = "overwrite",
) -> int:
    from tool.disk import core

    try:
        attachment_id = int(attachment_text)
        expected_size = int(size_text)
        expected_block_size = int(block_size_text)
        info = core.disk_info(identifier)
        if (
            info.raw_node != raw_node
            or info.total_size != expected_size
            or info.block_size != expected_block_size
        ):
            raise core.SafetyError(f"{identifier} changed geometry or raw device before shredding")
        target = core.Target(info, attachment_id)
    except (ValueError, OSError, core.DiskError) as exc:
        print(f"ERROR: cannot open the selected disk for shredding: {exc}", file=sys.stderr)
        return 2
    if mode == "probe":
        try:
            core.revalidate_erasable(target)
        except core.DiskError as exc:
            print(f"ERROR: cannot inspect the selected disk for shredding: {exc}", file=sys.stderr)
            return 2
        return _ata_probe(raw_node)
    try:
        core.revalidate_unmounted(target)
    except core.DiskError as exc:
        print(f"ERROR: cannot access the selected disk for shredding: {exc}", file=sys.stderr)
        return 2
    if mode in {"erase", "recover"}:
        return _ata_action(raw_node, mode)
    if mode != "overwrite":
        print(f"ERROR: unsupported shred mode: {mode}", file=sys.stderr)
        return 2
    try:
        fd = os.open(raw_node, os.O_RDWR | getattr(os, "O_CLOEXEC", 0))
    except OSError as exc:
        print(f"ERROR: cannot open the selected disk for shredding: {exc}", file=sys.stderr)
        return 2
    try:
        revalidate = _revalidator(identifier, attachment_id, raw_node, expected_size, expected_block_size)
        revalidate()
        write_failures = _run_pass(
            fd,
            total_bytes=expected_size,
            block_size=expected_block_size,
            label="zero pass",
            revalidate=revalidate,
            verify=False,
        )
        try:
            os.fsync(fd)
        except OSError as exc:
            write_failures.add(0, f"fsync: {exc.strerror or exc}")
        try:
            if not core.backend.flush_device_cache(raw_node):
                print("NOTE: the device does not support a cache flush; verifying read-back anyway.")
        except core.DiskError as exc:
            write_failures.add(0, f"cache flush: {exc}")
        verify_failures = _run_pass(
            fd,
            total_bytes=expected_size,
            block_size=expected_block_size,
            label="zero verification",
            revalidate=revalidate,
            verify=True,
        )
    except (OSError, core.DiskError) as exc:
        print(f"ERROR: shredding stopped before verification completed: {exc}", file=sys.stderr)
        return 2
    finally:
        os.close(fd)
    error_count = write_failures.count + verify_failures.count
    if error_count:
        print(f"SHRED FAILED: {error_count} write, flush, or read-back errors; do not trust this disk.")
        return 1
    print(f"SHRED VERIFIED: wrote and read back zeroes across {expected_size} bytes.")
    return 0


def main(argv: Sequence[str] | None = None) -> int:
    arguments = list(sys.argv[1:] if argv is None else argv)
    if len(arguments) not in (5, 6):
        print("internal disk shred worker requires five arguments and an optional mode", file=sys.stderr)
        return 2
    return run(*arguments)


if __name__ == "__main__":
    raise SystemExit(main())
