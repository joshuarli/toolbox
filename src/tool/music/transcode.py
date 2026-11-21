"""Audio transcoding via ffmpeg.  Make audio files available in a taggable
container, preserving channel layout and metadata.

Sources already in a taggable container are left alone.  Sources in a
non-taggable container whose audio codec has a taggable native container are
remuxed losslessly (`opus` to Ogg Opus, `vorbis` to Ogg Vorbis, and so on).
Everything else is encoded to AAC, and `--encode` forces that path.

Accepts both files and directories.  Directories are walked recursively
for known audio extensions.
"""

import argparse
import json
import os
import secrets
import subprocess
import sys
from dataclasses import dataclass
from typing import Any

from tool.music.scan import collect_files
from tool.music.tags import is_writable

# Prefer Apple AudioToolbox encoder on macOS (hardware-accelerated, higher quality)
_AAC_ENCODER = "aac_at" if sys.platform == "darwin" else "aac"

AAC_EXT = ".m4a"
_BITRATE = "320k"

# Audio codecs that can move into a taggable container without re-encoding.
_REMUX_EXT = {
    "opus": ".opus",
    "vorbis": ".ogg",
    "flac": ".flac",
    "aac": ".m4a",
    "alac": ".m4a",
    "mp3": ".mp3",
}


def probe_audio(filepath: str) -> dict[str, Any] | None:
    """Return audio stream info (codec_name, channels, sample_rate) from ffprobe.

    Returns None if no audio stream could be found or ffprobe fails.
    """
    try:
        result = subprocess.run(
            [
                "ffprobe",
                "-v",
                "quiet",
                "-select_streams",
                "a:0",
                "-show_entries",
                "stream=codec_name,channels,sample_rate",
                "-of",
                "json",
                filepath,
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        data = json.loads(result.stdout)
        streams = data.get("streams", [])
        return streams[0] if streams else None
    except Exception:
        return None


def probe_codec(filepath: str) -> str | None:
    """Return the audio codec name from ffprobe, or None on failure."""
    info = probe_audio(filepath)
    if info is None or not info:
        return None
    codec = info.get("codec_name")
    return str(codec) if codec else None


def remux_extension(filepath: str) -> str | None:
    """Extension of the lossless remux target, or None when the source needs encoding."""
    if is_writable(filepath):
        return None
    return _REMUX_EXT.get(probe_codec(filepath) or "")


@dataclass(frozen=True)
class TranscodePlan:
    destination: str
    copy: bool
    skip: bool = False


def plan_transcode(filepath: str, dst: str | None = None) -> TranscodePlan:
    """Choose where and how *filepath* becomes taggable, without writing anything."""
    if dst is None and is_writable(filepath):
        return TranscodePlan(filepath, copy=False, skip=True)
    ext = remux_extension(filepath)
    if ext is not None and (dst is None or os.path.splitext(dst)[1].lower() == ext):
        return TranscodePlan(dst or os.path.splitext(filepath)[0] + ext, copy=True)
    return TranscodePlan(dst or os.path.splitext(filepath)[0] + AAC_EXT, copy=False)


def transcode_destination(filepath: str) -> str:
    """Where `transcode` writes for *filepath*, or the source when it is already taggable."""
    return plan_transcode(filepath).destination


def _staging_path(dst: str) -> str:
    """A destination-local hidden sibling with *dst*'s extension, so ffmpeg can infer the muxer."""
    directory, name = os.path.split(os.path.abspath(dst))
    stem, ext = os.path.splitext(name)
    return os.path.join(directory, f".{stem}.{secrets.token_hex(8)}{ext}")


def _discard(path: str) -> None:
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass


def _publish(staged: str, dst: str, *, overwrite: bool) -> bool:
    """Move *staged* to *dst*, refusing to replace an existing entry unless *overwrite*."""
    try:
        if overwrite:
            os.replace(staged, dst)
            return True
        try:
            os.link(staged, dst)
        except FileExistsError:
            return False
        except OSError:
            # exFAT and some network volumes have no hard links; check-then-rename
            # can replace an entry created in the gap.
            if os.path.lexists(dst):
                return False
            os.rename(staged, dst)
        return True
    except OSError as exc:
        print(f"error: could not publish {dst}: {exc}", file=sys.stderr)
        return False


def _remux(filepath: str, ext: str, dst: str | None, *, overwrite: bool) -> str | None:
    """Move the audio stream into a taggable container without re-encoding."""
    if dst is None:
        dst = os.path.splitext(filepath)[0] + ext
    if os.path.abspath(dst) == os.path.abspath(filepath):
        return None

    if not overwrite and os.path.lexists(dst):
        return None

    staged = _staging_path(dst)
    try:
        return _run_staged_remux(filepath, staged, dst, overwrite=overwrite)
    finally:
        _discard(staged)


def _run_staged_remux(filepath: str, staged: str, dst: str, *, overwrite: bool) -> str | None:
    try:
        subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-hide_banner",
                "-y" if overwrite else "-n",
                "-i",
                filepath,
                "-vn",
                "-c:a",
                "copy",
                "-map_metadata",
                "0",
                staged,
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            check=True,
        )
    except subprocess.CalledProcessError as exc:
        detail = (exc.stderr or "").strip().splitlines()
        if detail:
            print(detail[-1], file=sys.stderr)
        return None
    return dst if _publish(staged, dst, overwrite=overwrite) else None


def transcode(
    filepath: str,
    dst: str | None = None,
    *,
    overwrite: bool = False,
    encode: bool = False,
) -> str | None:
    """Make *filepath* available in a taggable container.

    A source that is already taggable is returned unchanged.  Otherwise the audio is
    remuxed losslessly when its codec has a taggable container, and encoded to AAC
    only when it does not or when *encode* is set.  Returns the taggable path, or
    None on failure.
    """
    if encode:
        return transcode_to_aac(filepath, dst=dst, overwrite=overwrite)
    plan = plan_transcode(filepath, dst)
    if plan.skip:
        return filepath
    if plan.copy:
        return _remux(filepath, os.path.splitext(plan.destination)[1], plan.destination, overwrite=overwrite)
    return transcode_to_aac(filepath, dst=dst, overwrite=overwrite)


def transcode_to_aac(filepath: str, dst: str | None = None, *, overwrite: bool = False) -> str | None:
    """Transcode *filepath* to AAC at 320k in an M4A container.

    Preserves channel layout and copies metadata from the source.
    If *dst* is given, writes there; otherwise derives the path from
    *filepath* by replacing the extension with .m4a. Existing output is refused
    unless *overwrite* is true. The output is staged beside the destination and
    published only after ffmpeg succeeds, so a failure leaves no partial file.
    Returns the path to the new file, or None on failure.
    """
    if dst is None:
        base = os.path.splitext(filepath)[0]
        dst = base + AAC_EXT

    # ffmpeg can return success after logging that -n refused an existing output.
    if not overwrite and os.path.lexists(dst):
        return None

    staged = _staging_path(dst)
    try:
        return _run_staged_aac(filepath, staged, dst, overwrite=overwrite)
    finally:
        _discard(staged)


def _run_staged_aac(filepath: str, staged: str, dst: str, *, overwrite: bool) -> str | None:
    try:
        subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-hide_banner",
                "-y" if overwrite else "-n",
                "-i",
                filepath,
                "-c:a",
                _AAC_ENCODER,
                "-b:a",
                _BITRATE,
                "-vn",
                "-map_metadata",
                "0",
                staged,
            ],
            stdout=subprocess.DEVNULL,
            check=True,
        )
    except subprocess.CalledProcessError:
        return None
    return dst if _publish(staged, dst, overwrite=overwrite) else None


def configure_parser(p: argparse.ArgumentParser) -> None:
    p.description = (
        "Transcode audio to AAC in an M4A container, or remux losslessly into a "
        "taggable container when the codec allows it."
    )
    p.add_argument("paths", nargs="*", default=["."], help="audio files or directories to transcode")
    p.add_argument("-o", "--output", help="output path (only valid for a single input file)")
    p.add_argument("--overwrite", action="store_true", help="replace existing output files")
    p.add_argument("--encode", action="store_true", help="encode to AAC even when a lossless remux is possible")


def run(args: argparse.Namespace) -> None:
    files = collect_files(args.paths)

    if not files:
        print("No audio files found.", file=sys.stderr)
        sys.exit(1)

    if args.output and len(files) > 1:
        print("error: -o/--output can only be used with a single input file", file=sys.stderr)
        sys.exit(1)

    failed = 0
    for fp, _ in files:
        src = str(fp)
        info = probe_audio(src)
        if info is None:
            print(f"error: no audio stream found in {src}", file=sys.stderr)
            failed += 1
            continue

        codec = info.get("codec_name", "?")
        channels = info.get("channels")
        ch_map = {1: "mono", 2: "stereo", 6: "5.1", 8: "7.1"}
        ch_label = ch_map.get(channels, f"{channels}ch") if channels else "?"

        dst = args.output or None
        plan = None if args.encode else plan_transcode(src, dst)
        if plan is not None and plan.skip:
            print(f"{src}: already taggable, left alone")
            continue

        result = transcode(src, dst=dst, overwrite=args.overwrite, encode=args.encode)
        if result is None:
            print(f"error: transcode failed: {src}", file=sys.stderr)
            failed += 1
        else:
            action = "encoded" if plan is None or not plan.copy else "remuxed"
            if len(files) > 1:
                print(f"{src} → {result} ({action}, {codec}, {ch_label})")
            else:
                print(f"Source: {codec}, {ch_label}")
                print(f"Wrote: {result} ({action})")

    if failed:
        sys.exit(1)


def main() -> None:
    parser = argparse.ArgumentParser()
    configure_parser(parser)
    run(parser.parse_args())


if __name__ == "__main__":
    main()
