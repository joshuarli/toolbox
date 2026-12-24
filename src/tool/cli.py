from __future__ import annotations

import argparse
import sys
from collections.abc import Sequence

from tool import disk
from tool.disk.errors import DiskError
from tool.help import CommandParser
from tool.movies import cli as movies_cli


def build_parser() -> argparse.ArgumentParser:
    parser = CommandParser(
        prog="tool",
        description="Focused personal command-line tools.",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    disk_parser = subparsers.add_parser(
        "disk", example="tool disk",
        help="inspect, scan, benchmark or destructively qualify disks with fio",
    )
    disk.configure_parser(disk_parser)

    movies_parser = subparsers.add_parser(
        "movies", example="tool movies scan .",
        help="encode, audit, and remux local video files",
    )
    movies_cli.configure_parser(movies_parser)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    if not (sys.argv[1:] if argv is None else argv):
        parser.print_help()
        return 0
    args = parser.parse_args(argv)
    handler = args.handler
    try:
        result = handler(args)
        return int(result) if result is not None else 0
    except KeyboardInterrupt:
        print("\nInterrupted.", file=sys.stderr)
        return 130
    except Exception as exc:
        from tool.disk.preflight import PreflightError

        if isinstance(exc, (PreflightError, DiskError)):
            print(f"ERROR: {exc}", file=sys.stderr)
            return 2
        raise
