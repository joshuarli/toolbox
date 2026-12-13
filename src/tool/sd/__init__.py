"""Destructively qualify an SD card or removable raw disk with fio."""

from __future__ import annotations

import argparse
from typing import Any

from tool.sd.errors import SafetyError, SdError

__all__ = ["SafetyError", "SdError", "configure_parser", "run"]


def configure_parser(parser: argparse.ArgumentParser) -> None:
    parser.description = "Destructively qualify an SD card or removable raw disk with fio."
    parser.add_argument(
        "disk",
        nargs="?",
        default=None,
        help="whole disk identifier: disk4 or /dev/disk4 (omit for interactive picker)",
    )
    parser.add_argument(
        "--seconds",
        type=int,
        default=30,
        help="seconds per performance workload (default: 30)",
    )
    parser.add_argument(
        "--verify-only",
        action="store_true",
        help="verify data written by a previous full run without rewriting it",
    )


def run(args: argparse.Namespace) -> int:
    from tool.sd.core import run as _run

    return _run(args)


def __getattr__(name: str) -> Any:  # noqa: ANN401 -- PEP 484 mandates Any here
    import importlib

    try:
        return getattr(importlib.import_module("tool.sd.core"), name)
    except AttributeError:
        raise AttributeError(f"module {__name__!r} has no attribute {name!r}") from None
