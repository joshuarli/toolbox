"""Inspect, scan, benchmark, qualify and shred whole disks."""

from __future__ import annotations

import argparse
from enum import StrEnum
from pathlib import Path

__all__ = ["configure_parser", "run"]

_INTERRUPT = (
    "Ctrl-C stops after fio finishes its current I/O, writes no report and exits 130; "
    "a second Ctrl-C exits without waiting."
)


class ShredMode(StrEnum):
    NAIVE = "naive"
    OVERWRITE = "overwrite"
    PROBE = "probe"
    ERASE = "erase"
    RECOVER = "recover"


def configure_parser(parser: argparse.ArgumentParser) -> None:
    parser.description = "List physical disks, or inspect, scan, benchmark, qualify or shred one."
    parser.set_defaults(handler=run)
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
    scan.description = f"Read every byte without writing and report I/O errors. {_INTERRUPT}"
    bench.description = f"Run read-only performance workloads. {_INTERRUPT}"
    qualify.description = (
        "ERASE a removable or external disk: benchmark, write and verify its full capacity. "
        f"{_INTERRUPT} An interrupted run leaves the disk partly overwritten and unmounted."
    )
    shred.description = (
        "Naive mode destroys partition maps and scatters random writes. Data remains recoverable. "
        "Use --overwrite for a slower host zero pass and complete read-back. An interrupted device erase "
        "may leave ATA Security enabled; --recover clears only toolbox's temporary password."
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


def run(args: argparse.Namespace) -> int:
    from tool.disk.core import run as _run

    return _run(args)
