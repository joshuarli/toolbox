from __future__ import annotations

import argparse
import sys
from collections.abc import Sequence

from tool import sd
from tool.help import CommandParser
from tool.movies import cli as movies_cli
from tool.sd.errors import SdError


def build_parser() -> argparse.ArgumentParser:
    parser = CommandParser(
        prog="tool",
        description="Focused personal command-line tools.",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    sd_parser = subparsers.add_parser(
        "sd", example="tool sd --verify-only disk7",
        help="destructively qualify SD/removable media with fio",
    )
    sd.configure_parser(sd_parser)
    sd_parser.set_defaults(handler=sd.run, needs_preflight=True)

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
        if getattr(args, "needs_preflight", False):
            from tool.sd import preflight

            args.preflight = preflight.run_preflight()
        result = handler(args)
        return int(result) if result is not None else 0
    except KeyboardInterrupt:
        print("\nInterrupted.", file=sys.stderr)
        return 130
    except Exception as exc:
        from tool.sd.preflight import PreflightError

        if isinstance(exc, (PreflightError, SdError)):
            print(f"ERROR: {exc}", file=sys.stderr)
            return 2
        raise
