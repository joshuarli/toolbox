"""Burn down a library's tagging queue.

Walks a directory, skips files that already carry durable identity, remuxes
non-taggable containers losslessly when their codec allows it, and autotags the
rest.  Ambiguous matches are reported for `music tag` rather than guessed.
"""

import argparse
import os
import shutil
import subprocess
import sys
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

from tool.music.api.acoustid import (
    ACOUSTID_KEY_HINT,
    AcoustIDError,
    ensure_acoustid_key,
)
from tool.music.api.musicbrainz import MusicBrainzRequestError
from tool.music.constants import GOLD, GREEN, GREY, RED
from tool.music.scan import collect_files
from tool.music.tag import autotag_match
from tool.music.tags import TagWriteError, is_writable, read_tags
from tool.music.transcode import (
    probe_codec,
    remux_extension,
    transcode,
    transcode_destination,
)
from tool.music.ui import bold, colored


@dataclass(frozen=True)
class Outcome:
    status: str
    path: str
    target: str | None = None
    artist: str | None = None
    title: str | None = None
    remuxed: bool = False
    method: str | None = None
    duration_delta: float | None = None
    reason: str | None = None


STATUS_COLOR = {
    "tagged-release": GREEN,
    "tagged-recording": GOLD,
    "needs-manual": GREY,
    "needs-conversion": RED,
    "failed": RED,
}
STATUS_TEXT = {
    "tagged-release": "tagged",
    "tagged-recording": "tagged recording",
    "needs-manual": "needs manual",
    "needs-conversion": "needs conversion",
    "failed": "failed",
}


# Decoded PCM frames a stream-copy remux may add or drop at either end, measured
# with FFmpeg 9.0.2 over every remux_extension mapping.  FLAC, ALAC and MP3
# remux byte-identically; Opus differs by at most 64 frames, Vorbis by 128, and
# AAC by 992 (bounded here at one 1024-sample AAC frame).
_REMUX_PADDING_FRAMES = {"opus": 64, "vorbis": 128, "aac": 1024}


@dataclass(frozen=True)
class _Conversion:
    target: str | None
    verified: bool = False
    reason: str | None = None


def _remux(src: str) -> _Conversion:
    """Reuse a conversion of *src* only when it verifies, or create a new one."""
    dst = transcode_destination(src)
    if os.path.lexists(dst):
        reason = _remux_verified(src, dst)
        if reason is not None:
            return _Conversion(None, reason=f"collision: {dst} is not this source's conversion ({reason})")
        return _Conversion(dst, verified=True)
    return _Conversion(transcode(src))


def _decoded_pcm(path: str) -> tuple[bytes, int] | None:
    """Decode *path* to PCM as (payload, sample-frame width), or None on failure."""
    try:
        result = subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-hide_banner",
                "-loglevel",
                "error",
                "-i",
                path,
                "-map",
                "a:0",
                "-c:a",
                "pcm_s16le",
                "-f",
                "wav",
                "-",
            ],
            capture_output=True,
            check=True,
        )
    except (subprocess.CalledProcessError, OSError):
        return None
    wav = result.stdout
    fmt = wav.find(b"fmt ")
    marker = wav.find(b"data")
    if fmt == -1 or marker == -1 or len(wav) < fmt + 22:
        return None
    frame_bytes = int.from_bytes(wav[fmt + 20 : fmt + 22], "little")
    if frame_bytes <= 0:
        return None
    return wav[marker + 8 :], frame_bytes


def _first_mismatch(src: bytes, target: bytes, width: int, src_start: int, target_start: int, frames: int) -> int:
    src_view = memoryview(src)[src_start * width : (src_start + frames) * width]
    target_view = memoryview(target)[target_start * width : (target_start + frames) * width]
    if src_view == target_view:
        return frames
    low, high = 0, frames
    while low < high:
        middle = (low + high + 1) // 2
        if src_view[: middle * width] == target_view[: middle * width]:
            low = middle
        else:
            high = middle - 1
    return low


def _frame_slack(src: bytes, target: bytes, width: int) -> int | None:
    """Fewest leading and trailing frames to ignore so the overlap matches exactly."""
    src_frames = len(src) // width
    target_frames = len(target) // width
    shifts = {0}
    for anchor in (min(src_frames // 2, 4096), min(src_frames // 3, 2048), min(src_frames // 4, 8192)):
        shingle = bytes(memoryview(src)[anchor * width : (anchor + 64) * width])
        if len(shingle) < 64 * width:
            continue
        position = target.find(shingle)
        while position != -1:
            if position % width == 0:
                shifts.add(anchor - position // width)
                break
            position = target.find(shingle, position + 1)
    best = None
    for shift in shifts:
        src_start = max(shift, 0)
        target_start = max(-shift, 0)
        common = min(src_frames - src_start, target_frames - target_start)
        if common <= 0:
            continue
        matched = _first_mismatch(src, target, width, src_start, target_start, common)
        if matched <= 0:
            continue
        slack = abs(shift) + (src_frames - src_start - matched) + (target_frames - target_start - matched)
        if best is None or slack < best:
            best = slack
    return best


def _remux_verified(src: str, target: str) -> str | None:
    """Return None when *target* carries all of *src*'s decoded audio, else the reason it does not."""
    decoded_src = _decoded_pcm(src)
    decoded_target = _decoded_pcm(target)
    if decoded_src is None or decoded_target is None:
        return "could not decode audio from both files"
    src_pcm, src_width = decoded_src
    target_pcm, target_width = decoded_target
    if src_width != target_width:
        return "decoded audio differs; the target is not this conversion"
    slack = _frame_slack(src_pcm, target_pcm, src_width)
    allowed = _REMUX_PADDING_FRAMES.get(probe_codec(src) or "", 0)
    if slack is None or slack > allowed:
        return "decoded audio differs; the target is not this conversion"
    return None


def process(src: str, *, delete_source: bool) -> Outcome:
    """Tag one file, converting its container first when that is lossless.

    A non-taggable source with no lossless container is reported instead of being
    re-encoded, so the queue never silently loses audio quality.
    """
    if read_tags(src).is_complete():
        return Outcome("already-complete", src)

    target = src
    remuxed = False
    if not is_writable(src):
        if remux_extension(src) is None:
            return Outcome("needs-conversion", src)
        conversion = _remux(src)
        if conversion.target is None:
            return Outcome("failed", src, reason=conversion.reason)
        target = conversion.target
        remuxed = True
        if delete_source:
            if not conversion.verified:
                reason = _remux_verified(src, target)
                if reason is not None:
                    return Outcome("failed", src, target=target, remuxed=True, reason=reason)
            try:
                os.remove(src)
            except OSError as exc:
                return Outcome("failed", src, target=target, remuxed=True, reason=str(exc))

    converted_target = target if remuxed else None
    if remuxed and read_tags(target).is_complete():
        return Outcome("already-complete", src, target=converted_target, remuxed=remuxed)

    try:
        written = autotag_match(target)
    except SystemExit:
        return Outcome("failed", src, target=converted_target, remuxed=remuxed)

    if written is None:
        return Outcome("needs-manual", src, target=converted_target, remuxed=remuxed)
    meta = written.meta
    status = "tagged-release" if bool(meta.musicbrainz_albumid) else "tagged-recording"
    return Outcome(
        status,
        src,
        target=converted_target,
        artist=meta.artist,
        title=meta.title,
        remuxed=remuxed,
        method=written.method,
        duration_delta=written.duration_delta,
    )


def _print_outcome(outcome: Outcome) -> None:
    if outcome.status == "already-complete":
        return
    color = STATUS_COLOR[outcome.status]
    label = STATUS_TEXT[outcome.status]
    line = f"  {colored(f'{label:<17s}', color)} {outcome.path}"
    if outcome.remuxed and outcome.target is not None:
        line += f" → {outcome.target}"
    if outcome.status.startswith("tagged"):
        line += f"  {outcome.artist} — {outcome.title}"
        if bool(outcome.method) and outcome.method != "fingerprint":
            evidence = outcome.method.replace("fingerprint+", "fingerprint + ")
            if outcome.duration_delta is not None:
                evidence += f", Δ{outcome.duration_delta:.1f}s"
            line += colored(f"  ({evidence})", GREY)
        if outcome.status == "tagged-recording":
            line += colored("  (release needs `tool music tag`)", GREY)
    elif outcome.status == "needs-conversion":
        line += colored("  (`tool music transcode` first)", GREY)
    elif outcome.status == "needs-manual":
        line += colored(f"  (`tool music tag {outcome.target or outcome.path}`)", GREY)
    if outcome.reason is not None:
        line += colored(f"  ({outcome.reason})", GREY)
    print(line, flush=True)


def _derived_duplicate(src: str, input_paths: set[str]) -> bool:
    """Whether *src* is a non-taggable source whose remux output is also in the queue."""
    if is_writable(src):
        return False
    dst = transcode_destination(src)
    if os.path.abspath(dst) == os.path.abspath(src):
        return False
    return os.path.lexists(dst) and str(Path(dst).resolve()) in input_paths


def _dry_run(files: list[tuple[Path, str]]) -> None:
    input_paths = {str(fp.resolve()) for fp, _ in files}
    queued = 0
    for fp, display in files:
        if _derived_duplicate(str(fp), input_paths):
            continue
        if read_tags(str(fp)).is_complete():
            continue
        queued += 1
        if not is_writable(str(fp)):
            ext = remux_extension(str(fp))
            if ext is None:
                label = colored(f"{'needs conversion':<25s}", RED)
                print(f"  {label} {display}")
                continue
            label = colored(f"{'remux + tag':<25s}", GOLD)
            print(f"  {label} {display} → {Path(display).with_suffix(ext)}")
        else:
            label = colored(f"{'tag':<25s}", GREEN)
            print(f"  {label} {display}")
    if queued == 0:
        print("Nothing to do — every file already has durable identity.")
    else:
        print(f"\n  {queued} files would be processed.")


def configure_parser(p: argparse.ArgumentParser) -> None:
    p.description = (
        "Burn down a tagging queue: skip files that already carry MusicBrainz identity, "
        "remux non-taggable containers losslessly, and autotag unambiguous matches. "
        "Ambiguous files are reported for `music tag`."
    )
    p.add_argument("paths", nargs="+", help="directories or files to tag")
    p.add_argument(
        "--dry-run",
        action="store_true",
        help="list what would be processed without network access or writes",
    )
    p.add_argument(
        "--delete-source",
        action="store_true",
        help="remove the original after a lossless remux verifies",
    )


def run(args: argparse.Namespace) -> None:
    files = collect_files(args.paths)
    if not files:
        print("No audio files found.")
        return

    if args.dry_run:
        _dry_run(files)
        return

    if shutil.which("fpcalc") is None:
        print("error: fpcalc not found. Install chromaprint.", file=sys.stderr)
        sys.exit(1)
    if not ensure_acoustid_key():
        print(f"error: no AcoustID API key; {ACOUSTID_KEY_HINT}", file=sys.stderr)
        sys.exit(1)

    counts: Counter[str] = Counter()
    input_paths = {str(fp.resolve()) for fp, _ in files}
    print(bold(f"  Tagging {len(files)} files"))
    try:
        for fp, _ in files:
            if _derived_duplicate(str(fp), input_paths):
                counts["derived-duplicate"] += 1
                continue
            outcome = process(str(fp), delete_source=args.delete_source)
            counts[outcome.status] += 1
            if outcome.remuxed:
                counts["remuxed"] += 1
            _print_outcome(outcome)
    except (AcoustIDError, MusicBrainzRequestError, TagWriteError) as exc:
        print(f"\nerror: {exc}", file=sys.stderr)
        sys.exit(1)

    tagged = counts["tagged-release"] + counts["tagged-recording"]
    print()
    print(
        f"  {tagged} tagged ({counts['tagged-release']} with release, "
        f"{counts['tagged-recording']} recording only), "
        f"{counts['needs-manual']} need manual, "
        f"{counts['needs-conversion']} need conversion, "
        f"{counts['failed']} failed, "
        f"{counts['already-complete']} already complete"
    )
    if counts["remuxed"]:
        print(f"  {counts['remuxed']} files remuxed losslessly")
    if counts["derived-duplicate"]:
        print(f"  {counts['derived-duplicate']} sources skipped (their remux output is in the queue)")
    if counts["failed"]:
        sys.exit(1)


def main() -> None:
    parser = argparse.ArgumentParser()
    configure_parser(parser)
    run(parser.parse_args())
