from __future__ import annotations

import argparse
import sys
from collections.abc import Sequence

from tool import sd
from tool.browser_require import BrowserExtraMissingError
from tool.help import CommandParser
from tool.movies import cli as movies_cli
from tool.music import cli as music_cli
from tool.sd import preflight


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
        help="encode/audit video files and manage a Letterboxd-backed movie library",
    )
    movies_cli.configure_parser(movies_parser)

    music_parser = subparsers.add_parser(
        "music", example="tool music scan .",
        help="audit/scan/tag/transcode a local audio library",
    )
    music_cli.configure_parser(music_parser)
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
            args.preflight = preflight.run_preflight()
        result = handler(args)
        return int(result) if result is not None else 0
    except KeyboardInterrupt:
        print("\nInterrupted.", file=sys.stderr)
        return 130
    except (preflight.PreflightError, sd.SdError, BrowserExtraMissingError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
