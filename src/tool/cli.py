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


def _disk_entry() -> Path:
    override = os.environ.get("TOOL_DISK_ENTRY")
    if override is not None:
        return Path(override)
    packaged = Path(__file__).parent / "disk_xsh" / "disk.xsh"
    if packaged.is_file():
        return packaged
    return Path(__file__).resolve().parents[2] / "xsh" / "disk" / "disk.xsh"


def _movies_entry() -> Path:
    override = os.environ.get("TOOL_MOVIES_ENTRY")
    if override is not None:
        return Path(override)
    packaged = Path(__file__).parent / "movies_xsh" / "movies.xsh"
    if packaged.is_file():
        return packaged
    return Path(__file__).resolve().parents[2] / "xsh" / "movies" / "movies.xsh"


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
    if rest == ["--help-top"]:
        return "HELP_TOP"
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


def _movies_help_const_for(rest: list[str]) -> str | None:
    if len(rest) == 3 and rest[0] == "generate-library" and rest[2] in {"-h", "--help"}:
        if rest[1] == "generate":
            return "HELP_GENERATE_LIBRARY_GENERATE"
        if rest[1] == "fetch":
            return "HELP_GENERATE_LIBRARY_FETCH"
    if len(rest) == 2 and rest[1] in {"-h", "--help"}:
        if rest[0] == "scan":
            return "HELP_SCAN"
        if rest[0] == "merge-srt":
            return "HELP_MERGE_SRT"
        if rest[0] == "mkvtomp4":
            return "HELP_MKVTOMP4"
        if rest[0] == "loudnorm":
            return "HELP_LOUDNORM"
        if rest[0] == "prepare":
            return "HELP_PREPARE"
        if rest[0] == "optimize":
            return "HELP_OPTIMIZE"
        if rest[0] == "convert":
            return "HELP_CONVERT"
        if rest[0] == "inspect":
            return "HELP_INSPECT"
        if rest[0] == "compare":
            return "HELP_COMPARE"
        if rest[0] == "encode":
            return "HELP_ENCODE"
    return None


def _run_entry(entry: Path, rest: list[str], help_const: str | None) -> int:
    try:
        if not entry.is_file():
            raise RuntimeError(f"could not locate the entry point at {entry}")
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


def _run_disk(rest: list[str]) -> int:
    return _run_entry(_disk_entry(), rest, _help_const_for(rest))


def _run_movies(rest: list[str]) -> int:
    return _run_entry(_movies_entry(), rest, _movies_help_const_for(rest))


def build_parser() -> argparse.ArgumentParser:
    parser = CommandParser(
        prog="tool",
        description="Focused personal command-line tools.",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    subparsers.add_parser(
        "disk", example="tool disk",
        help="inspect, scan, benchmark, qualify or shred disks",
    )
    movies_parser = subparsers.add_parser(
        "movies", example="tool movies scan .",
        help="encode, audit, and remux local video files",
    )
    movies_cli.configure_parser(movies_parser)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    argv_list = list(sys.argv[1:] if argv is None else argv)
    if not argv_list or argv_list in (["-h"], ["--help"]):
        return _run_disk(["--help-top"])
    if argv_list[:1] == ["disk"]:
        return _run_disk(argv_list[1:])
    if argv_list[:1] == ["movies"] and len(argv_list) > 1 and argv_list[1] in {"scan", "merge-srt", "mkvtomp4", "loudnorm", "prepare", "optimize", "convert", "inspect", "compare", "encode"}:
        return _run_movies(argv_list[1:])
    if len(argv_list) > 2 and argv_list[:1] == ["movies"] and argv_list[1] == "generate-library" and argv_list[2] in {"generate", "fetch"}:
        return _run_movies(argv_list[1:])
    parser = build_parser()
    args = parser.parse_args(argv_list)
    handler = args.handler
    try:
        result = handler(args)
        return int(result) if result is not None else 0
    except KeyboardInterrupt:
        print("\nInterrupted.", file=sys.stderr)
        return 130
