from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import subprocess
import sys
import urllib.request
from collections.abc import Sequence
from pathlib import Path

from tool.help import CommandParser
from tool.movies import cli as movies_cli

_DISK_INTERRUPT = (
    "Ctrl-C stops after the current I/O operation, writes no report and exits 130; "
    "a second Ctrl-C exits without waiting."
)


def configure_disk_parser(parser: argparse.ArgumentParser) -> None:
    parser.description = "List physical disks, or inspect, scan, benchmark, qualify or shred one."
    commands = parser.add_subparsers(dest="disk_command")

    info = commands.add_parser(
        "info", example="tool disk info disk4", help="show identity, geometry, transport and SMART status"
    )
    scan = commands.add_parser(
        "scan", example="tool disk scan disk4", help="read every byte without writing and report I/O errors"
    )
    bench = commands.add_parser(
        "bench", example="tool disk bench --seconds 10 disk4", help="run read-only performance workloads"
    )
    qualify = commands.add_parser(
        "qualify",
        example="tool disk qualify --verify-only disk4",
        help="ERASE a removable or external disk: benchmark, write and verify its full capacity",
    )
    shred = commands.add_parser(
        "shred",
        example="tool disk shred sdg",
        help="scramble disk metadata by default (data remains recoverable)",
    )
    info.description = "Show identity, geometry, transport and SMART status without writing."
    scan.description = f"Read every byte without writing and report I/O errors. {_DISK_INTERRUPT}"
    bench.description = f"Run read-only performance workloads. {_DISK_INTERRUPT}"
    qualify.description = (
        "ERASE a removable or external disk: benchmark, write and verify its full capacity. "
        f"{_DISK_INTERRUPT} An interrupted run leaves the disk partly overwritten and unmounted."
    )
    shred.description = (
        "Naive mode destroys partition maps and scatters random writes. Data remains recoverable. "
        "Use --overwrite for a slower host zero pass and complete read-back. An interrupted device erase "
        "may leave ATA Security enabled; --recover clears only toolbox's temporary password. "
        f"{_DISK_INTERRUPT}"
    )
    for command in (info, scan, bench, qualify, shred):
        command.add_argument(
            "disk",
            nargs="*",
            default=[],
            help="whole disk identifier(s): disk4, sdb or /dev/sdb; repeat for multiple disks (omit for interactive picker)",
        )
    erase_mode = shred.add_mutually_exclusive_group()
    erase_mode.add_argument(
        "--naive", action="store_true", help="scramble disk and partition edges plus scattered regions (default)"
    )
    erase_mode.add_argument(
        "--ata", action="store_true", help="request ATA Enhanced Security Erase on a supported drive"
    )
    erase_mode.add_argument(
        "--overwrite",
        action="store_true",
        help="use one host zero pass and full read-back verification (slow; remapped flash cells are not covered)",
    )
    erase_mode.add_argument(
        "--multi-pass",
        action="store_true",
        help="reserved for a future multi-pass erase mode; currently refuses without changing the disk",
    )
    erase_mode.add_argument(
        "--crypto-erase",
        action="store_true",
        help="reserved for a future cryptographic erase mode; currently refuses without changing the disk",
    )
    erase_mode.add_argument(
        "--recover",
        action="store_true",
        help="clear toolbox's temporary ATA password after an interrupted device erase",
    )
    for command in (bench, qualify):
        command.add_argument(
            "--seconds",
            type=int,
            default=30,
            help="seconds per performance workload (default: 30)",
        )
    for command in (scan, bench):
        command.add_argument(
            "--unmount",
            action="store_true",
            help="unmount the disk before running and leave it unmounted (cleanest results; qualify always unmounts)",
        )
    for command in (scan, bench, qualify):
        command.add_argument(
            "--report",
            type=Path,
            default=None,
            help="write a JSON report to this new file (default: no report)",
        )
    qualify.add_argument(
        "--verify-only",
        action="store_true",
        help="verify data written by a previous qualification without rewriting it",
    )
    qualify.add_argument(
        "--sampled",
        action="store_true",
        help="write and verify sampled regions (~2%% of capacity) instead of the full disk; much faster on large disks, not a full erase",
    )


def _disk_entry() -> Path:
    override = os.environ.get("TOOL_DISK_ENTRY")
    if override is not None:
        return Path(override)
    packaged = Path(__file__).parent / "disk_xsh" / "disk.xsh"
    if packaged.is_file():
        return packaged
    return Path(__file__).resolve().parents[2] / "xsh" / "disk" / "disk.xsh"


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def _acquire_runtime(entry: Path) -> Path:
    override = os.environ.get("TOOL_XSH")
    if override is not None:
        return Path(override)
    system = platform.system()
    machine = platform.machine()
    if system == "Darwin" and machine in {"arm64", "aarch64"}:
        target = "aarch64-apple-darwin"
    elif system == "Linux" and machine in {"arm64", "aarch64"}:
        target = "aarch64-unknown-linux-musl"
    elif system == "Linux" and machine in {"x86_64", "amd64"}:
        target = "x86_64-unknown-linux-musl"
    else:
        raise RuntimeError(f"no XSH runtime pinned for {system} {machine}")
    lock = entry.parent / "xsh-runtime.lock"
    url = sha256 = ""
    expected_size = 0
    for line in lock.read_text().splitlines():
        parts = line.split()
        if len(parts) >= 4 and parts[0] == target:
            url, sha256 = parts[1], parts[3]
            expected_size = int(parts[2]) if parts[2].isdigit() else 0
            break
    if not url:
        raise RuntimeError(f"no XSH runtime pinned for {target}")
    cache_root = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "tool-xsh"
    product = cache_root / sha256
    if product.is_file() and _sha256_file(product) == sha256:
        return product
    cache_root.mkdir(parents=True, exist_ok=True)
    staging = cache_root / f".{sha256}.{os.getpid()}.tmp"
    try:
        digest = hashlib.sha256()
        total = 0
        with urllib.request.urlopen(url, timeout=120) as response, staging.open("wb") as out:
            while chunk := response.read(1 << 20):
                total += len(chunk)
                if expected_size and total > expected_size:
                    raise RuntimeError("downloaded XSH runtime exceeds the pinned size")
                digest.update(chunk)
                out.write(chunk)
        if expected_size and total != expected_size:
            raise RuntimeError("downloaded XSH runtime has the wrong size")
        if digest.hexdigest() != sha256:
            raise RuntimeError("downloaded XSH runtime failed hash verification")
        staging.chmod(0o755)
        staging.replace(product)
    finally:
        staging.unlink(missing_ok=True)
    return product


def _help_const_for(rest: list[str]) -> str | None:
    if rest in (["-h"], ["--help"]):
        return "HELP_DISK"
    if len(rest) == 2 and rest[1] in {"-h", "--help"} and rest[0] in {"info", "scan", "bench", "qualify", "shred"}:
        return f"HELP_{rest[0].upper()}"
    return None


def _frozen_help(entry: Path, const_name: str) -> str | None:
    prefix = f"export const {const_name}: Str = "
    for line in (entry.parent / "helptexts.xsh").read_text().splitlines():
        if line.startswith(prefix):
            parsed: object = json.loads(line[len(prefix) :])
            return parsed if isinstance(parsed, str) else None
    return None


def _run_disk(rest: list[str]) -> int:
    try:
        entry = _disk_entry()
        if not entry.is_file():
            raise RuntimeError(f"could not locate the disk entry point at {entry}")
        help_const = _help_const_for(rest)
        if help_const is not None:
            help_text = _frozen_help(entry, help_const)
            if help_text is not None:
                sys.stdout.write(help_text)
                return 0
        runtime = _acquire_runtime(entry)
        completed = subprocess.run([str(runtime), str(entry), "--", *rest], check=False)
    except KeyboardInterrupt:
        print("\nInterrupted.", file=sys.stderr)
        return 130
    except (OSError, RuntimeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    if completed.returncode < 0:
        return 128 - completed.returncode
    return completed.returncode


def build_parser() -> argparse.ArgumentParser:
    parser = CommandParser(
        prog="tool",
        description="Focused personal command-line tools.",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    disk_parser = subparsers.add_parser(
        "disk", example="tool disk",
        help="inspect, scan, benchmark, qualify or shred disks",
    )
    configure_disk_parser(disk_parser)

    movies_parser = subparsers.add_parser(
        "movies", example="tool movies scan .",
        help="encode, audit, and remux local video files",
    )
    movies_cli.configure_parser(movies_parser)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    argv_list = list(sys.argv[1:] if argv is None else argv)
    if argv_list[:1] == ["disk"]:
        return _run_disk(argv_list[1:])
    parser = build_parser()
    if not argv_list:
        parser.print_help()
        return 0
    args = parser.parse_args(argv_list)
    handler = args.handler
    try:
        result = handler(args)
        return int(result) if result is not None else 0
    except KeyboardInterrupt:
        print("\nInterrupted.", file=sys.stderr)
        return 130
