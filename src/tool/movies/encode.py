#!/usr/bin/env python3
"""
High-quality movie encoder: Apple VideoToolbox HEVC + AudioToolbox AAC.

Usage: movies-cli encode [options] <preset> <file-or-dir> [file-or-dir ...]
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from tool.movies import probe
from tool.movies.crop import CropRect, detect_crop
from tool.movies.publish import (
    atomic_replace,
    fsync_directory,
    fsync_file,
    publish_outputs,
    remove_if_same_identity,
)

# VideoToolbox -q:v maps directly to kVTCompressionPropertyKey_Quality (0.0–1.0).
# ffmpeg divides by 100, so -q:v 85 → quality 0.85.  Higher = better quality.

# BPP settings for H.265 VideoToolbox output. HQ stays quality-driven VBR with
# a cap; UHQ uses fixed bitrate because VT ignores normal average bitrate mode.
HQ_BPP_CEILING = 0.075
WEB_BPP_TARGET = 0.013
UHQ_BPP_TARGET = 0.070

# Sources scoring at or above this threshold are already well-encoded;
# re-encoding risks generation loss and is skipped unless forced.
QUALITY_SKIP_THRESHOLD = 72


PRESETS = {
    "hq": {
        "desc": "H.265/VT q85 VBR cap 0.075 BPP 10-bit  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": 85,
        "bpp_ceiling": HQ_BPP_CEILING,
        "scale": None,
    },
    "hq-720": {
        "desc": "H.265/VT q85 VBR cap 0.075 BPP 10-bit capped to 720p  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": 85,
        "bpp_ceiling": HQ_BPP_CEILING,
        "scale": 720,
    },
    "sq-720": {
        "desc": "H.265/VT q60 CQ 10-bit capped to 720p  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": 60,
        "scale": 720,
    },
    "web": {
        "desc": "H.265/VT fixed 0.013 BPP 10-bit size-preserving web re-encode  AAC-LC/AT source-capped  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": None,
        "bpp_target": WEB_BPP_TARGET,
        "constant_bit_rate": True,
        "scale": None,
    },
    "uhq": {
        "desc": "H.265/VT fixed 0.070 BPP 10-bit  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": None,
        "bpp_target": UHQ_BPP_TARGET,
        "constant_bit_rate": True,
        "scale": None,
    },
    "x265-hq": {
        "desc": "libx265 CRF 22 slow 10-bit  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "x265",
        "crf": 22,
        "scale": None,
    },
}


@dataclass
class EncodeTask:
    src: Path
    dst: Path
    info: probe.ProbeInfo
    duration: float
    audio_streams: list[probe.ProbeStream]
    subtitle_streams: list[probe.ProbeStream]
    crop: CropRect | None = None
    src_identity: tuple[int, int, int, int] | None = None
    selection_explicit: bool = False


@dataclass(frozen=True)
class FileQuality:
    score: int
    size_bytes: int
    video_bpp: float
    flags: set[str]
    stream_counts: dict[str, int]
    subtitle_codecs: list[str]


LOSSLESS_MOV_TEXT_SUB_CODECS = {"subrip", "srt", "webvtt", "mov_text", "text", "ttml"}
SIDECAR_SUB_CODECS = {"dvd_subtitle", "vobsub"}
SELECTABLE_SUB_CODECS = LOSSLESS_MOV_TEXT_SUB_CODECS | SIDECAR_SUB_CODECS


@dataclass
class ProgressStatus:
    name: str
    pct: float = 0.0
    fps: float | None = None
    speed: str = ""


@dataclass(frozen=True)
class FfmpegProgress:
    frame: int | None
    fps: float | None
    total_size: int | None
    out_time_us: int | None
    speed: str
    progress: str
    raw: dict[str, str]

    @classmethod
    def from_fields(cls, fields: dict[str, str]) -> FfmpegProgress:
        return cls(
            frame=_optional_int(fields.get("frame")),
            fps=_optional_float(fields.get("fps")),
            total_size=_optional_int(fields.get("total_size")),
            out_time_us=_optional_int(fields.get("out_time_us")),
            speed=fields.get("speed", ""),
            progress=fields.get("progress", ""),
            raw=dict(fields),
        )

    @property
    def out_time_seconds(self) -> float | None:
        return self.out_time_us / 1_000_000 if self.out_time_us is not None else None


def _optional_int(value: str | None) -> int | None:
    try:
        return int(value) if value is not None and value != "N/A" else None
    except ValueError:
        return None


def _optional_float(value: str | None) -> float | None:
    try:
        return float(value) if value is not None and value != "N/A" else None
    except ValueError:
        return None


def iter_ffmpeg_progress(lines: Iterable[str]) -> Iterable[FfmpegProgress]:
    fields: dict[str, str] = {}
    for raw in lines:
        line = raw.strip()
        if not line or "=" not in line:
            continue
        key, value = line.split("=", 1)
        fields[key] = value
        if key == "progress":
            yield FfmpegProgress.from_fields(fields)
            fields = {}
    if fields:
        yield FfmpegProgress.from_fields(fields)


class ProgressDisplay:
    def __init__(self, enabled: bool) -> None:
        self.enabled = enabled
        self.statuses: dict[str, ProgressStatus] = {}
        self.lines_rendered = 0
        self.last_render = 0.0
        self.lock = threading.Lock()

    def start(self, name: str) -> None:
        with self.lock:
            self.statuses[name] = ProgressStatus(name=name)
            if self.enabled:
                self._render_locked(force=True)
            else:
                print(f"Start:  {name}")

    def update(self, name: str, pct: float, fps: float | None, speed: str) -> None:
        with self.lock:
            status = self.statuses.get(name)
            if not status:
                return
            status.pct = max(status.pct, pct)
            status.fps = fps
            status.speed = speed
            if self.enabled:
                self._render_locked()

    def finish(self, name: str, message: str) -> None:
        with self.lock:
            self.statuses.pop(name, None)
            if self.enabled:
                self._clear_locked()
                print(message)
                self._render_locked(force=True)
            else:
                print(message)

    def fail(self, name: str, message: str) -> None:
        with self.lock:
            self.statuses.pop(name, None)
            if self.enabled:
                self._clear_locked()
                sys.stdout.flush()
                print(message, file=sys.stderr)
                self._render_locked(force=True)
            else:
                sys.stdout.flush()
                print(message, file=sys.stderr)

    def close(self) -> None:
        with self.lock:
            if self.enabled:
                self._clear_locked()

    def _clear_locked(self) -> None:
        if not self.lines_rendered:
            return
        sys.stdout.write(f"\033[{self.lines_rendered}F\033[J")
        sys.stdout.flush()
        self.lines_rendered = 0

    def _render_locked(self, force: bool = False) -> None:
        now = time.monotonic()
        if not force and now - self.last_render < 0.5:
            return
        self._clear_locked()
        if not self.statuses:
            self.last_render = now
            return
        columns = max(40, shutil.get_terminal_size((100, 20)).columns)
        lines = [_progress_header(columns)]
        for status in sorted(self.statuses.values(), key=lambda s: s.name.lower()):
            pct = min(status.pct, 1.0)
            lines.append(_progress_line(status, pct, columns))
        sys.stdout.write("\n".join(lines) + "\n")
        sys.stdout.flush()
        self.lines_rendered = len(lines)
        self.last_render = now


def _is_hdr(video_stream: probe.ProbeStream) -> bool:
    return video_stream.color_transfer.lower() in probe.HDR_TRANSFERS


def _default_sdr_color(video_stream: probe.ProbeStream, field: str) -> str:
    unknown = {"", "unknown", "unspecified"}
    raw = video_stream.get(field)
    value = str(raw).lower() if raw else ""
    if value not in unknown:
        return value
    if video_stream.width and video_stream.width <= 720:
        return "smpte170m"
    return "bt709"


def color_args(video_stream: probe.ProbeStream, hdr_policy: str) -> list[str]:
    """Return ffmpeg color metadata flags for the output stream.

    Handles four fields: colorspace (matrix), primaries, transfer, and range.
    HDR sources are rejected by default; explicit retag/tonemap policies output bt709/tv.
    For SDR sources, preserves source tags (BT.601 for SD, BT.709 for HD).
    Falls back to bt709/tv for unknown/unspecified values.
    """
    trc = video_stream.color_transfer.lower()
    range_tag = video_stream.color_range.lower()

    if trc in probe.HDR_TRANSFERS:
        if hdr_policy == "abort":
            raise ValueError("HDR source requires --hdr-policy retag or --hdr-policy tonemap")
        return [
            "-colorspace",
            "bt709",
            "-color_primaries",
            "bt709",
            "-color_trc",
            "bt709",
            "-color_range",
            "tv",
        ]

    out_cs = _default_sdr_color(video_stream, "color_space")
    out_pri = _default_sdr_color(video_stream, "color_primaries")
    out_trc = _default_sdr_color(video_stream, "color_transfer")
    out_range = range_tag if range_tag in ("tv", "pc") else "tv"
    return [
        "-colorspace",
        out_cs,
        "-color_primaries",
        out_pri,
        "-color_trc",
        out_trc,
        "-color_range",
        out_range,
    ]


def _pixel_format_chroma(pix_fmt: str) -> str:
    """Return the source pixel format's chroma layout.

    VideoToolbox's default ``p010le`` is 4:2:0.  Selecting it unconditionally
    silently throws away chroma samples from 4:2:2 (and 4:4:4) sources, so the
    encode path needs to inspect the source layout before choosing an output
    format.  ``unknown`` is kept distinct from 4:2:0 so an unfamiliar format
    cannot be reduced by accident.
    """
    normalized = pix_fmt.lower()
    if any(token in normalized for token in ("yuv444", "yuvj444", "yuva444", "ayuv", "nv24", "p410")):
        return "444"
    if any(token in normalized for token in ("yuv422", "yuvj422", "yuva422", "p210", "nv16", "uyvy422", "v210")):
        return "422"
    if any(token in normalized for token in ("yuv420", "yuvj420", "yuva420", "p010", "nv12")):
        return "420"
    return "unknown"


def _pixel_format_bit_depth(pix_fmt: str) -> int:
    """Return the source pixel format bit depth, defaulting to 8-bit."""
    normalized = pix_fmt.lower()
    for depth in (16, 14, 12, 11, 10, 9):
        if str(depth) in normalized:
            return depth
    return 8


def _videotoolbox_video_format(video_stream: probe.ProbeStream | None) -> tuple[str, str]:
    """Choose a VT pixel format/profile without reducing source chroma.

    VideoToolbox exposes a 10-bit 4:2:2 path as ``p210le``/``main42210``.
    It does not expose a 4:4:4 HEVC profile through this encoder, so refusing
    that input is safer than silently converting it to 4:2:0.
    """
    pix_fmt = video_stream.pix_fmt if video_stream else ""
    chroma = _pixel_format_chroma(pix_fmt)
    bit_depth = _pixel_format_bit_depth(pix_fmt)
    if bit_depth > 10:
        raise ValueError(
            f"VideoToolbox cannot preserve {bit_depth}-bit source pixel format {pix_fmt!r}; "
            "use a format-preserving software encoder for this source"
        )
    if chroma == "422":
        return "p210le", "main42210"
    if chroma == "420" or not pix_fmt:
        return "p010le", "main10"
    if chroma == "444":
        raise ValueError(
            f"VideoToolbox cannot preserve 4:4:4 source pixel format {pix_fmt!r}; "
            "use a format-preserving software encoder for this source"
        )
    raise ValueError(
        f"VideoToolbox cannot preserve source pixel format {pix_fmt!r}; "
        "use a format-preserving software encoder for this source"
    )


def _x265_video_format(video_stream: probe.ProbeStream | None, destructive: bool) -> tuple[str, str]:
    """Choose an x265 pixel format/profile.

    Non-destructive encodes keep the historical yuv420p10le/main10 output.
    Destructive encodes preserve the source's chroma layout so a re-encode
    never silently discards chroma samples; an unfamiliar layout refuses
    rather than reduce it.
    """
    if not destructive:
        return "yuv420p10le", "main10"
    pix_fmt = video_stream.pix_fmt if video_stream else ""
    chroma = _pixel_format_chroma(pix_fmt)
    bit_depth = _pixel_format_bit_depth(pix_fmt)
    if bit_depth > 10:
        raise ValueError(
            f"x265 cannot preserve {bit_depth}-bit source pixel format {pix_fmt!r}; "
            "use a format-preserving encoder for this source"
        )
    if chroma == "420" or not pix_fmt:
        return "yuv420p10le", "main10"
    if chroma == "422":
        return "yuv422p10le", "main422-10"
    if chroma == "444":
        return "yuv444p10le", "main444-10"
    raise ValueError(
        f"x265 cannot preserve source pixel format {pix_fmt!r}; "
        "use a format-preserving encoder for this source"
    )


def _hdr_tonemap_filter(pixel_format: str = "p010le") -> str:
    return (
        "zscale=t=linear:npl=100,format=gbrpf32le,"
        "tonemap=tonemap=hable:desat=0,"
        f"zscale=t=bt709:p=bt709:m=bt709:r=tv,format={pixel_format}"
    )


def _audio_ordinal(info: probe.ProbeInfo, audio_stream: probe.ProbeStream) -> int:
    for ordinal, stream in enumerate(info.audio_streams):
        if stream.index == audio_stream.index:
            return ordinal
    return 0


def _preserve_subtitle_streams(info: probe.ProbeInfo) -> list[probe.ProbeStream]:
    return [stream for stream in info.subtitle_streams if stream.codec_name.lower() in SELECTABLE_SUB_CODECS]


def _default_subtitle_streams(info: probe.ProbeInfo) -> list[probe.ProbeStream]:
    return [
        stream
        for stream in info.subtitle_streams
        if stream.codec_name.lower() in probe.TEXT_SUB_CODECS
        and _stream_language(stream).lower() in {"en", "eng", "english"}
    ]


def _mp4_subtitle_streams(subtitle_streams: list[probe.ProbeStream]) -> list[probe.ProbeStream]:
    return [stream for stream in subtitle_streams if stream.codec_name.lower() in LOSSLESS_MOV_TEXT_SUB_CODECS]


def _sidecar_subtitle_streams(subtitle_streams: list[probe.ProbeStream]) -> list[probe.ProbeStream]:
    return [stream for stream in subtitle_streams if stream.codec_name.lower() in SIDECAR_SUB_CODECS]


def _mp4_sub_args(subtitle_streams: list[probe.ProbeStream]) -> list[str]:
    subtitle_streams = _mp4_subtitle_streams(subtitle_streams)
    if not subtitle_streams:
        return []
    args: list[str] = []
    for stream in subtitle_streams:
        args += ["-map", f"0:{stream.index}"]
    args += ["-c:s", "mov_text"]
    return args


def _safe_sidecar_part(value: str) -> str:
    safe = "".join(ch.lower() if ch.isalnum() else "-" for ch in value.strip())
    safe = "-".join(part for part in safe.split("-") if part)
    return safe or "und"


def subtitle_sidecar_path(dst: Path, stream: probe.ProbeStream) -> Path:
    lang = _safe_sidecar_part(_stream_language(stream))
    return dst.with_name(f"{dst.stem}.s{stream.index}.{lang}.mks")


def _sidecar_codec_matches(path: Path, stream: probe.ProbeStream) -> bool:
    try:
        info = probe.ffprobe(path)
    except (RuntimeError, subprocess.TimeoutExpired, FileNotFoundError):
        return False
    codecs = [sub.codec_name.lower() for sub in info.subtitle_streams]
    return codecs == [stream.codec_name.lower()]


def extract_subtitle_sidecars(
    src: Path, dst: Path, subtitle_streams: list[probe.ProbeStream], stage_dir: Path | None = None
) -> tuple[bool, str, list[Path]]:
    sidecar_streams = _sidecar_subtitle_streams(subtitle_streams)
    if not sidecar_streams:
        return True, "", []
    final_paths = [subtitle_sidecar_path(dst, stream) for stream in sidecar_streams]
    if stage_dir is not None:
        outputs = [stage_dir / path.name for path in final_paths]
        result = _extract_sidecars(src, sidecar_streams, outputs)
        if not result[0]:
            return result[0], result[1], []
        return True, "", outputs
    with tempfile.TemporaryDirectory(prefix=".movies-encode-sidecars-", dir=dst.parent) as stage:
        outputs = [Path(stage) / path.name for path in final_paths]
        ok, err = _extract_sidecars(src, sidecar_streams, outputs)
        if not ok:
            return False, err, []
        try:
            for output in outputs:
                fsync_file(output)
            publish_outputs(list(zip(outputs, final_paths, strict=True)))
        except (OSError, RuntimeError) as e:
            return False, str(e), []
    return True, "", final_paths


def _extract_sidecars(
    src: Path, sidecar_streams: list[probe.ProbeStream], outputs: list[Path]
) -> tuple[bool, str]:
    for stream, out in zip(sidecar_streams, outputs, strict=True):
        cmd = [
            "ffmpeg",
            "-nostdin",
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-i",
            str(src),
            "-map",
            f"0:{stream.index}",
            "-c:s",
            "copy",
            "-f",
            "matroska",
            str(out),
        ]
        try:
            result = subprocess.run(cmd, capture_output=True, text=True, timeout=120, check=False)
        except (OSError, subprocess.TimeoutExpired) as e:
            return False, str(e)
        if result.returncode != 0:
            out.unlink(missing_ok=True)
            return False, result.stderr
        try:
            intact = out.is_file() and out.stat().st_size > 0
        except OSError:
            intact = False
        if not intact or not _sidecar_codec_matches(out, stream):
            out.unlink(missing_ok=True)
            return False, f"sidecar for stream {stream.index} is missing, empty, or corrupt"
    return True, ""



def build_cmd(
    src: Path,
    dst: Path,
    preset: dict[str, Any],
    info: probe.ProbeInfo,
    hdr_policy: str,
    audio_streams: list[probe.ProbeStream] | None = None,
    subtitle_streams: list[probe.ProbeStream] | None = None,
    crop: CropRect | None = None,
    destructive: bool = False,
) -> list[str]:
    audio_streams = audio_streams if audio_streams is not None else info.audio_streams[:1]
    subtitle_streams = subtitle_streams if subtitle_streams is not None else _default_subtitle_streams(info)

    video = info.first_video
    col_args = (
        color_args(video, hdr_policy)
        if video
        else [
            "-colorspace",
            "bt709",
            "-color_primaries",
            "bt709",
            "-color_trc",
            "bt709",
            "-color_range",
            "tv",
        ]
    )

    # avg_frame_rate reflects actual presentation cadence; r_frame_rate is the
    # codec-declared timebase and can be double for interlaced or VFR sources,
    # which would inflate the BPP ceiling.
    fps = (probe.parse_fps(video.avg_frame_rate) or probe.parse_fps(video.r_frame_rate)) if video else 0.0

    encoder = preset.get("encoder", "vt")
    if encoder == "vt":
        vt_pixel_format, vt_profile = _videotoolbox_video_format(video)
        x265_pixel_format, x265_profile = "", ""
    else:
        vt_pixel_format, vt_profile = "", ""
        x265_pixel_format, x265_profile = _x265_video_format(video, destructive)

    field_order = video.field_order.lower() if video else ""
    is_interlaced = field_order not in ("", "progressive", "unknown")

    scale = preset.get("scale")
    vf_filters: list[str] = []
    if crop:
        vf_filters.append(crop.ffmpeg_filter)
    if video and _is_hdr(video) and hdr_policy == "tonemap":
        vf_filters.append(_hdr_tonemap_filter(vt_pixel_format or "p010le"))
    if is_interlaced:
        # One progressive frame per field; 29.97i becomes 59.94p.
        vf_filters.append("bwdif=mode=send_field")
    if scale:
        vf_filters.append(f"scale='if(gt(iw,ih),-2,min(iw,{scale}))':'if(gt(iw,ih),min(ih,{scale}),-2)'")

    # ~10-second max GOP: bounds seek distance anywhere in the film without
    # meaningfully hurting compression on typical content.
    gop_frames = max(int((fps * 2 if is_interlaced else fps) * 10), 1) if fps else 240

    if encoder == "vt":
        w = crop.width if crop else (video.width if video else 0)
        h = crop.height if crop else (video.height if video else 0)
        quality_args: list[str] = []
        bitrate_args: list[str] = []
        maxrate_args: list[str] = []
        if preset.get("q") is not None:
            quality_args = ["-q:v", str(preset["q"])]
        if w and h and fps:
            # bwdif send_field doubles output fps, so double the ceiling too.
            output_fps = fps * 2 if is_interlaced else fps
            bpp_target = preset.get("bpp_target")
            if bpp_target:
                bitrate_args = ["-b:v", str(int(bpp_target * w * h * output_fps))]
                if preset.get("constant_bit_rate"):
                    bitrate_args += ["-constant_bit_rate", "true"]
            bpp_ceiling = preset.get("bpp_ceiling")
            if bpp_ceiling:
                cap = int(bpp_ceiling * w * h * output_fps)
                # 4× bufsize gives VT room to spend bits on complex scenes after quiet ones.
                maxrate_args = ["-maxrate", str(cap), "-bufsize", str(cap * 4)]

        video_args = [
            "-c:v",
            "hevc_videotoolbox",
            "-tag:v",
            "hvc1",  # AVFoundation/QuickTime require hvc1 for hardware decode
            *quality_args,
            *bitrate_args,
            "-profile:v",
            vt_profile,
            "-pix_fmt",
            vt_pixel_format,  # 10-bit output while preserving 4:2:0/4:2:2 chroma
            *col_args,
            "-spatial_aq",
            "1",  # adaptive quantisation: more bits to complex regions
            "-fps_mode",
            "passthrough",
            "-prio_speed",
            "false",
            "-g",
            str(gop_frames),
            "-force_key_frames",
            "chapters",
            *maxrate_args,
        ]
    else:  # x265
        # aq-mode=3: HEVC auto-variance AQ, better than mode 2 for film grain.
        # psy-rd/psy-rdoq preserve texture that rate-distortion would otherwise discard.
        # no-open-gop: disables cross-GOP references for cleaner seeking/cutting.
        # keyint: matches VT's max GOP for consistent seek behaviour across presets.
        x265_params = f"aq-mode=3:aq-strength=0.8:psy-rd=2.0:psy-rdoq=1.0:no-open-gop=1:keyint={gop_frames}"
        video_args = [
            "-c:v",
            "libx265",
            "-tag:v",
            "hvc1",  # AVFoundation/QuickTime require hvc1 for hardware decode
            "-crf",
            str(preset["crf"]),
            "-preset",
            "slow",
            "-profile:v",
            x265_profile,
            "-pix_fmt",
            x265_pixel_format,
            *col_args,
            "-x265-params",
            x265_params,
            "-fps_mode",
            "passthrough",
            "-force_key_frames",
            "chapters",
        ]

    map_args = ["-map", "0:V:0"]
    audio_args: list[str] = []
    for out_idx, audio_stream in enumerate(audio_streams):
        map_args += ["-map", f"0:{audio_stream.index}"]
        source_kbps = round(audio_stream.bit_rate / 1000) if audio_stream.bit_rate else None
        if source_kbps is None or not source_kbps:
            est = probe.probe_audio_br(src, _audio_ordinal(info, audio_stream))
            source_kbps = round(est / 1000) if est is not None and est else None
        audio_br = probe.target_audio_bitrate(audio_stream.channels or 2, source_kbps or None)
        audio_args += [f"-c:a:{out_idx}", "aac_at", f"-b:a:{out_idx}", audio_br]

    return [
        "ffmpeg",
        "-nostdin",
        "-hide_banner",
        "-loglevel",
        "error",
        "-stats_period",
        "1",
        "-progress",
        "pipe:1",
        "-i",
        str(src),
        *map_args,
        # Text subs converted to mov_text (the only MP4-compatible subtitle format).
        # Selected VobSub/DVD subs are extracted as subtitle-only Matroska sidecars.
        # Other image-based subs are dropped — they cannot be stored in MP4.
        # Font attachments are also dropped; MP4 has no attachment stream type.
        *_mp4_sub_args(subtitle_streams),
        *video_args,
        *(["-vf", ",".join(vf_filters)] if vf_filters else []),
        *audio_args,
        # faststart rewrites the file to place the moov atom at the front,
        # enabling AirPlay and HTTP streaming to begin playback immediately.
        "-movflags",
        "+faststart",
        "-map_metadata",
        "0",
        "-map_chapters",
        "0",
        str(dst),
    ]


def fmt_size(n: int) -> str:
    if n >= 1_000_000_000:
        return f"{n / 1e9:.2f} GB"
    if n >= 1_000_000:
        return f"{n / 1e6:.1f} MB"
    return f"{n / 1000:.0f} KB"


def _csv_range(values: list[int]) -> str:
    return ",".join(str(value) for value in values)


def _stream_language(stream: probe.ProbeStream) -> str:
    return str(stream.tags.get("language") or "und")


def _stream_title(stream: probe.ProbeStream) -> str:
    title = str(stream.tags.get("title") or "").strip()
    return f" ({title})" if title else ""


def _describe_audio_choice(num: int, stream: probe.ProbeStream) -> str:
    ch_label = probe.CHANNEL_NAMES.get(stream.channels, f"{stream.channels}ch") if stream.channels else "?"
    br = f", {round(stream.bit_rate / 1000)} kbps" if stream.bit_rate else ""
    return (
        f"  {num}. stream {stream.index}: {_stream_language(stream)} "
        f"{stream.codec_name} {ch_label}{br}{_stream_title(stream)}"
    )


def _describe_subtitle_choice(num: int, stream: probe.ProbeStream) -> str:
    codec = stream.codec_name.lower()
    note = " -> sidecar .mks" if codec in SIDECAR_SUB_CODECS else ""
    return f"  {num}. {_stream_language(stream)} {codec}{note}"


def _parse_csv_numbers(value: str, max_num: int, *, allow_none: bool) -> list[int] | None:
    raw = value.strip().lower()
    if allow_none and raw in {"0", "none", "no"}:
        return []
    parts = [part.strip() for part in raw.split(",") if part.strip()]
    if not parts:
        return None
    nums: list[int] = []
    for part in parts:
        if not part.isdigit():
            return None
        num = int(part)
        if num < 1 or num > max_num or num in nums:
            return None
        nums.append(num)
    return nums


def _choose_streams(
    label: str,
    streams: list[probe.ProbeStream],
    default_nums: list[int],
    describe: Callable[[int, probe.ProbeStream], str],
    *,
    allow_none: bool = False,
    compatible_codecs: set[str] | None = None,
) -> list[probe.ProbeStream]:
    if not streams:
        return []

    print(f"{label} tracks:")
    for num, stream in enumerate(streams, 1):
        print(describe(num, stream))

    prompt = f"Keep {label.lower()} tracks [{_csv_range(default_nums)}]"
    if allow_none:
        prompt += " (0 for none)"
    prompt += ": "

    while True:
        try:
            answer = input(prompt)
        except EOFError:
            answer = ""
        nums = default_nums if not answer.strip() else _parse_csv_numbers(answer, len(streams), allow_none=allow_none)
        if nums is None:
            print(f"Enter comma-separated numbers from 1 to {len(streams)}.")
            continue
        selected = [streams[num - 1] for num in nums]
        if compatible_codecs is not None and compatible_codecs:
            incompatible = [s.codec_name.lower() for s in selected if s.codec_name.lower() not in compatible_codecs]
            if incompatible:
                print(
                    f"Cannot keep these subtitle codecs in MP4 or supported sidecars: {', '.join(sorted(set(incompatible)))}."
                )
                continue
        return selected


def select_tracks(
    info: probe.ProbeInfo, *, interactive: bool | None = None, preserve_all: bool = False
) -> tuple[list[probe.ProbeStream], list[probe.ProbeStream]]:
    if interactive is None:
        interactive = bool(sys.stdin.isatty())
    default_audio = info.audio_streams[:1]
    default_subs = _default_subtitle_streams(info)
    if not interactive:
        if preserve_all:
            return list(info.audio_streams), _preserve_subtitle_streams(info)
        return default_audio, default_subs

    if len(info.audio_streams) > 1:
        audio = _choose_streams(
            "Audio",
            info.audio_streams,
            [1],
            _describe_audio_choice,
        )
    else:
        audio = default_audio
    compatible_sub_nums = [
        num for num, stream in enumerate(info.subtitle_streams, 1) if stream.codec_name.lower() in SELECTABLE_SUB_CODECS
    ]
    subtitles = _choose_streams(
        "Subtitle",
        info.subtitle_streams,
        compatible_sub_nums,
        _describe_subtitle_choice,
        allow_none=True,
        compatible_codecs=SELECTABLE_SUB_CODECS,
    )
    return audio, subtitles


def _truncate_middle(text: str, max_len: int) -> str:
    if len(text) <= max_len:
        return text
    if max_len <= 3:
        return text[:max_len]
    head = (max_len - 3) // 2
    tail = max_len - 3 - head
    return f"{text[:head]}...{text[-tail:]}"


def _fit_terminal_line(line: str, columns: int) -> str:
    limit = max(columns - 1, 1)
    return line if len(line) <= limit else line[:limit]


def _progress_line(status: ProgressStatus, pct: float, columns: int) -> str:
    for bar_w in (24, 18, 12, 8):
        filled = int(bar_w * pct)
        bar = "█" * filled + "░" * (bar_w - filled)
        speed = status.speed or "-"
        fps = f"{status.fps:.1f}" if status.fps is not None else "-"
        prefix = f"  [{bar}] {pct * 100:5.1f}% {fps:>7} {speed:>7}  "
        name_len = columns - len(prefix) - 1
        if name_len >= 12 or bar_w == 8:
            return _fit_terminal_line(prefix + _truncate_middle(status.name, max(name_len, 1)), columns)
    raise AssertionError("unreachable")


def _progress_header(columns: int) -> str:
    prefix = "  Progress"
    suffix = "     FPS   Speed  File"
    return _fit_terminal_line(f"{prefix:<35}{suffix}", columns)


def locked_print(message: str, lock: threading.Lock | None = None) -> None:
    if lock:
        with lock:
            print(message)
    else:
        print(message)


def _applescript_string(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def notify_user(title: str, message: str) -> None:
    if sys.platform != "darwin" or not sys.stdout.isatty() or shutil.which("osascript") is None:
        return
    script = f'display notification "{_applescript_string(message)}" with title "{_applescript_string(title)}"'
    try:
        subprocess.run(
            ["osascript", "-e", script],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
            check=False,
        )
    except OSError, subprocess.TimeoutExpired:
        pass


def run_encode(
    cmd: list[str],
    duration: float,
    label: str | None = None,
    progress_display: ProgressDisplay | None = None,
) -> tuple[bool, str]:
    """Run ffmpeg, streaming progress on stdout, errors on stderr."""
    proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    assert proc.stdout is not None
    assert proc.stderr is not None
    stdout = proc.stdout
    stderr = proc.stderr

    stderr_buf: list[str] = []
    stderr_thread = threading.Thread(target=lambda: stderr_buf.append(stderr.read()), daemon=True)
    stderr_thread.start()

    bar_w = 34
    next_milestone = 10
    for progress in iter_ffmpeg_progress(stdout):
        secs = progress.out_time_seconds
        if secs is None or duration <= 0:
            continue
        pct = min(secs / duration, 1.0)
        if label is not None and label and progress_display:
            progress_display.update(label, pct, progress.fps, progress.speed)
            continue
        if label is not None and label:
            milestone = int(pct * 100)
            if milestone >= next_milestone:
                locked_print(f"  {label}: {min(milestone, 100)}%")
                next_milestone += 10
            continue
        filled = int(bar_w * pct)
        bar = "█" * filled + "░" * (bar_w - filled)
        print(f"\r  [{bar}] {pct * 100:5.1f}%", end="", flush=True)

    if label is None or not label:
        print()
    returncode = proc.wait()
    stderr_thread.join(timeout=1)
    assert isinstance(returncode, int)
    return returncode == 0, stderr_buf[0] if stderr_buf else ""


def _tail_lines(text: str, max_lines: int = 12) -> list[str]:
    return text.strip().splitlines()[-max_lines:]


def report_failure(
    src: Path,
    phase: str,
    reason: str,
    *,
    stderr: str = "",
    progress_display: ProgressDisplay | None = None,
    label: str | None = None,
) -> None:
    lines = [
        f"Failed: {src.name}",
        f"  Phase: {phase}",
        f"  Reason: {reason}",
    ]
    if stderr.strip():
        lines.append("  ffmpeg stderr:")
        lines.extend(f"    {line}" for line in _tail_lines(stderr))

    message = "\n".join(lines)
    sys.stdout.flush()
    if label is not None and label and progress_display:
        progress_display.fail(label, message)
    else:
        print(message, file=sys.stderr)


def _check_source_quality(src: Path, info: probe.ProbeInfo, assume_yes: bool) -> bool:
    """Return whether this source should be encoded."""
    analysis = probe.analyze_info(src, info)
    if "error" in analysis:
        return True

    v_info = analysis["video"]
    v_flags = analysis["video_flags"]
    if "not_h265" in v_flags:
        return True

    score, reasons = probe.quality_score(v_info, v_flags)
    if score < QUALITY_SKIP_THRESHOLD:
        return True

    level = "already excellent" if score >= 85 else "already a decent encode"
    if assume_yes:
        print(f"  Quality score: {score}/100 — {', '.join(reasons)}")
        print(f"  Source looks {level}; forcing encode because --yes was provided.")
        return True

    print(f"Skipping quality source: {src.name}")
    print(f"  Quality score: {score}/100 — {', '.join(reasons)}")
    print(f"  Source looks {level}. Use --yes to force a re-encode.")
    # notify_user("Encode skipped", f"{src.name} already scores {score}/100.")
    return False


def _flag_keys(flags: list[str]) -> set[str]:
    return {flag.split(":")[0] for flag in flags}


def _stream_counts(info: probe.ProbeInfo) -> dict[str, int]:
    counts: dict[str, int] = {}
    for stream in info.streams:
        if stream.codec_type == "video" and probe.is_image_video_stream(stream):
            continue
        counts[stream.codec_type] = counts.get(stream.codec_type, 0) + 1
    return counts


def _file_quality(path: Path) -> tuple[FileQuality | None, str]:
    try:
        info = probe.with_estimated_bitrates(path, probe.ffprobe(path))
    except (RuntimeError, subprocess.TimeoutExpired, FileNotFoundError) as e:
        return None, str(e)

    analysis = probe.analyze_info(path, info)
    if "error" in analysis:
        return None, str(analysis["error"])

    video_flags = analysis["video_flags"]
    audio_flags = analysis["audio_flags"]
    score, _ = probe.quality_score(analysis["video"], video_flags)
    return (
        FileQuality(
            score=score,
            size_bytes=path.stat().st_size,
            video_bpp=analysis["video"].get("bpp", 0.0),
            flags=_flag_keys(video_flags + audio_flags),
            stream_counts=_stream_counts(info),
            subtitle_codecs=[stream.codec_name.lower() for stream in info.subtitle_streams],
        ),
        "",
    )


def _expected_mp4_subtitle_codecs(src_codecs: list[str]) -> list[str]:
    expected: list[str] = []
    for codec in src_codecs:
        if codec in LOSSLESS_MOV_TEXT_SUB_CODECS:
            expected.append("mov_text")
        else:
            expected.append(codec)
    return expected


def _strictly_better_output(
    src: Path,
    dst: Path,
    selected_audio_count: int | None = None,
    selected_subtitle_codecs: list[str] | None = None,
) -> tuple[bool, str]:
    src_quality, src_error = _file_quality(src)
    if src_quality is None:
        return False, f"could not probe source quality: {src_error}"

    dst_quality, dst_error = _file_quality(dst)
    if dst_quality is None:
        return False, f"could not probe encoded quality: {dst_error}"

    src_counts = dict(src_quality.stream_counts)
    if selected_audio_count is not None:
        src_counts["audio"] = selected_audio_count
    if selected_subtitle_codecs is not None:
        src_counts["subtitle"] = len(selected_subtitle_codecs)
    src_subtitle_codecs = (
        selected_subtitle_codecs if selected_subtitle_codecs is not None else src_quality.subtitle_codecs
    )

    for stream_type, src_count in sorted(src_counts.items()):
        dst_count = dst_quality.stream_counts.get(stream_type, 0)
        if dst_count < src_count:
            return False, f"encoded file has fewer {stream_type} streams ({dst_count} < {src_count})"

    expected_subtitles = _expected_mp4_subtitle_codecs(src_subtitle_codecs)
    if dst_quality.subtitle_codecs != expected_subtitles:
        return False, (
            "encoded file changed subtitle codecs "
            f"(expected {', '.join(expected_subtitles) or 'none'}, "
            f"got {', '.join(dst_quality.subtitle_codecs) or 'none'})"
        )

    new_flags = dst_quality.flags - src_quality.flags
    if new_flags:
        return False, f"encoded file introduced quality flags: {', '.join(sorted(new_flags))}"
    if dst_quality.size_bytes > src_quality.size_bytes:
        pct = (dst_quality.size_bytes - src_quality.size_bytes) / src_quality.size_bytes * 100
        return False, f"encoded file is larger than source (+{pct:.1f}%)"
    if src_quality.video_bpp and dst_quality.video_bpp > src_quality.video_bpp:
        pct = (dst_quality.video_bpp - src_quality.video_bpp) / src_quality.video_bpp * 100
        return False, f"encoded video BPP is higher than source (+{pct:.1f}%)"
    if dst_quality.score <= src_quality.score:
        return False, f"encoded quality score {dst_quality.score} is not greater than source score {src_quality.score}"

    return True, f"quality score improved {src_quality.score} -> {dst_quality.score}"


def _destructive_preflight_reason(
    info: probe.ProbeInfo, *, selection_explicit: bool
) -> str | None:
    unsupported_subs = [
        stream.codec_name.lower()
        for stream in info.subtitle_streams
        if stream.codec_name.lower() not in SELECTABLE_SUB_CODECS
    ]
    if unsupported_subs and not selection_explicit:
        codecs = ", ".join(sorted(set(unsupported_subs)))
        return (
            f"source has subtitle tracks with codecs that cannot be preserved in MP4 or supported sidecars: {codecs}; "
            "refusing to discard them implicitly — re-run interactively to choose which tracks to keep or discard"
        )

    return None


def _is_interlaced(video: probe.ProbeStream | None) -> bool:
    field_order = video.field_order.lower() if video else ""
    return field_order not in ("", "progressive", "unknown")


def _round_even(value: float) -> int:
    return int(value) & ~1


def _expected_output_geometry(task: EncodeTask, preset: dict[str, Any]) -> tuple[int, int] | None:
    video = task.info.first_video
    if video is None:
        return None
    if task.crop:
        width, height = task.crop.width, task.crop.height
    else:
        width, height = video.width, video.height
    scale = preset.get("scale")
    if scale:
        scale = int(scale)
        if width > height:
            new_height = min(height, scale)
            width = max(2, _round_even(width * new_height / height))
            height = new_height
        else:
            new_width = min(width, scale)
            height = max(2, _round_even(height * new_width / width))
            width = new_width
    return width, height


def _expected_output_fps(task: EncodeTask) -> float | None:
    video = task.info.first_video
    if video is None:
        return None
    fps = probe.parse_fps(video.avg_frame_rate) or probe.parse_fps(video.r_frame_rate)
    if not fps:
        return None
    if _is_interlaced(video):
        fps *= 2
    return fps


def _decode_integrity_check(dst: Path) -> tuple[bool, str]:
    try:
        result = subprocess.run(
            ["ffmpeg", "-nostdin", "-hide_banner", "-v", "error", "-xerror", "-i", str(dst), "-f", "null", "-"],
            capture_output=True,
            text=True,
            timeout=7200,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        return False, str(e)
    if result.returncode == 0:
        return True, ""
    stderr = result.stderr.strip()
    if "null" in stderr and ("Unknown format" in stderr or "not known" in stderr or "Invalid argument" in stderr):
        print(f"Warning: ffmpeg build cannot run a decode-integrity pass (null muxer unavailable); accepting {dst.name} on the remaining checks")
        return True, ""
    return False, stderr


def _validate_output_structure(task: EncodeTask, preset: dict[str, Any], dst: Path) -> tuple[bool, str]:
    try:
        dst_info = probe.ffprobe(dst)
    except (RuntimeError, subprocess.TimeoutExpired, FileNotFoundError) as e:
        return False, f"could not probe encoded file: {e}"

    dst_video = dst_info.first_video
    if dst_video is None:
        return False, "encoded file has no video stream"
    if dst_video.codec_name.lower() != "hevc":
        return False, f"encoded video codec is {dst_video.codec_name!r}, expected 'hevc'"

    expected_geometry = _expected_output_geometry(task, preset)
    if expected_geometry is not None:
        expected_width, expected_height = expected_geometry
        if abs(dst_video.width - expected_width) > 2 or abs(dst_video.height - expected_height) > 2:
            return False, (
                f"encoded video geometry {dst_video.width}x{dst_video.height} does not match "
                f"expected {expected_width}x{expected_height}"
            )

    expected_fps = _expected_output_fps(task)
    if expected_fps is not None:
        dst_fps = probe.parse_fps(dst_video.avg_frame_rate) or probe.parse_fps(dst_video.r_frame_rate)
        if not dst_fps or abs(dst_fps - expected_fps) / expected_fps > 0.01:
            return False, f"encoded video cadence {dst_fps or 0:.3f} fps does not match expected {expected_fps:.3f} fps"

    dst_duration = dst_info.format.duration
    duration_tolerance = max(0.5, 0.005 * task.duration)
    if task.duration > 0 and abs(dst_duration - task.duration) > duration_tolerance:
        return False, (
            f"encoded timeline covers {dst_duration:.3f}s of {task.duration:.3f}s source "
            f"(tolerance {duration_tolerance:.3f}s)"
        )

    dst_audio = dst_info.audio_streams
    if len(dst_audio) != len(task.audio_streams):
        return False, f"encoded file has {len(dst_audio)} audio streams, expected {len(task.audio_streams)}"
    for stream in dst_audio:
        if stream.codec_name.lower() != "aac":
            return False, f"encoded audio codec is {stream.codec_name!r}, expected 'aac'"

    def language_key(stream: probe.ProbeStream) -> str:
        return str(stream.tags.get("language") or "und").lower()

    if sorted(language_key(s) for s in dst_audio) != sorted(language_key(s) for s in task.audio_streams):
        return False, "encoded audio track languages do not match the selected source tracks"

    expected_subtitle_codecs = _expected_mp4_subtitle_codecs(
        [stream.codec_name.lower() for stream in _mp4_subtitle_streams(task.subtitle_streams)]
    )
    dst_subtitle_codecs = [stream.codec_name.lower() for stream in dst_info.subtitle_streams]
    if dst_subtitle_codecs != expected_subtitle_codecs:
        return False, (
            f"encoded subtitle codecs {', '.join(dst_subtitle_codecs) or 'none'} do not match "
            f"expected {', '.join(expected_subtitle_codecs) or 'none'}"
        )

    decode_ok, decode_reason = _decode_integrity_check(dst)
    if not decode_ok:
        return False, f"encoded file failed the decode-integrity pass: {decode_reason}"

    return True, ""


def _task_final_paths(task: EncodeTask) -> list[Path]:
    paths = [task.dst]
    paths.extend(subtitle_sidecar_path(task.dst, stream) for stream in _sidecar_subtitle_streams(task.subtitle_streams))
    return paths


def _sidecar_final_paths(task: EncodeTask) -> list[Path]:
    return [subtitle_sidecar_path(task.dst, stream) for stream in _sidecar_subtitle_streams(task.subtitle_streams)]


def _validate_batch_manifest(tasks: list[EncodeTask]) -> None:
    claims: dict[Path, list[EncodeTask]] = {}
    for task in tasks:
        for path in _task_final_paths(task):
            claims.setdefault(path.resolve(), []).append(task)
    conflicts = {path: owners for path, owners in claims.items() if len(owners) > 1}
    if not conflicts:
        return
    lines = []
    for path, owners in sorted(conflicts.items()):
        names = ", ".join(sorted(str(task.src.name) for task in owners))
        lines.append(f"  {path}  (mapped by: {names})")
    raise ValueError("Conflicting output paths; refusing to start the batch:\n" + "\n".join(lines))


def _make_staging(dst: Path, tmp_root: Path | None) -> Path:
    parent = dst.parent
    if tmp_root is not None:
        try:
            same_filesystem = tmp_root.stat().st_dev == parent.stat().st_dev
        except OSError as e:
            raise RuntimeError(f"could not stat --tmp-dir {tmp_root}: {e}") from e
        if not same_filesystem:
            raise RuntimeError(
                f"--tmp-dir {tmp_root} is not on the same filesystem as the destination {parent}; "
                "staging must stay on the destination filesystem so publication can be atomic"
            )
        return Path(tempfile.mkdtemp(prefix=".movies-encode-", dir=tmp_root))
    return Path(tempfile.mkdtemp(prefix=".movies-encode-", dir=parent))


def collect_sources(paths: list[Path]) -> list[Path]:
    seen: set[Path] = set()
    sources: list[Path] = []
    for path in paths:
        if path.is_dir():
            candidates = sorted(
                p for p in path.rglob("*") if p.is_file() and p.suffix.lower() in probe.VIDEO_EXTENSIONS
            )
        elif path.is_file():
            candidates = [path]
        else:
            print(f"Skipping missing path: {path}", file=sys.stderr)
            continue
        for candidate in candidates:
            resolved = candidate.resolve()
            if resolved not in seen:
                seen.add(resolved)
                sources.append(candidate)
    return sources


def prepare_task(
    preset_name: str,
    src: Path,
    hdr_policy: str,
    assume_yes: bool,
    no_crop: bool = False,
    in_place: bool = False,
    delete_source: bool = False,
) -> EncodeTask | None:
    if not src.is_file():
        print(f"Skipping non-file: {src}", file=sys.stderr)
        return None

    if "-encoded-" in src.stem:
        print(f"Skipping already-encoded file: {src.name}")
        return None

    PRESETS[preset_name]
    destructive = in_place or delete_source
    if in_place:
        if src.suffix.lower() != ".mp4":
            print(f"Skipping non-mp4 source for --in-place: {src.name}", file=sys.stderr)
            return None
        dst = src
    else:
        dst = src.with_name(f"{src.stem}-encoded-{preset_name}.mp4")
        if dst.exists():
            print(f"Output already exists, skipping: {dst.name}")
            return None

    print(f"Source: {src.name}")
    try:
        info = probe.ffprobe(src)
    except RuntimeError as e:
        print(f"Error probing {src.name}: {e}", file=sys.stderr)
        return None
    info = probe.with_estimated_bitrates(src, info)

    duration = info.format.duration
    video = info.first_video
    if video and _is_hdr(video) and hdr_policy == "abort":
        print(f"Skipping HDR source: {src.name}  (use --hdr-policy retag or --hdr-policy tonemap)")
        return None

    if not _check_source_quality(src, info, assume_yes):
        return None

    crop_rect = None
    if video and not no_crop:
        crop_rect = detect_crop(src, duration, video.width, video.height)
        if crop_rect:
            print(f"  Crop: {crop_rect.width}x{crop_rect.height}+{crop_rect.x}+{crop_rect.y}")

    audio_streams, subtitle_streams = select_tracks(info, preserve_all=destructive)
    src_identity = None
    try:
        stat = src.stat()
        src_identity = (stat.st_dev, stat.st_ino, stat.st_mtime_ns, stat.st_size)
    except OSError as e:
        if destructive:
            print(
                f"Skipping {src.name}: cannot stat the source ({e}); "
                "a destructive encode cannot verify it afterwards",
                file=sys.stderr,
            )
            return None
    return EncodeTask(
        src=src,
        dst=dst,
        info=info,
        duration=duration,
        audio_streams=audio_streams,
        subtitle_streams=subtitle_streams,
        crop=crop_rect,
        src_identity=src_identity,
        selection_explicit=bool(sys.stdin.isatty()),
    )


def _stage_encode(
    task: EncodeTask,
    preset: dict[str, Any],
    hdr_policy: str,
    mode: str,
    progress_display: ProgressDisplay | None = None,
    label: str | None = None,
    tmp_root: Path | None = None,
) -> tuple[Path, Path, list[Path]] | None:
    """Encode into destination-local staging and validate.

    Returns (staging_dir, staged_mp4, staged_sidecars) with every artifact
    fsynced, or None after reporting the failure. Nothing is published to a
    final path here; the caller owns publication and rollback.
    """
    if mode != "plain":
        reason = _destructive_preflight_reason(task.info, selection_explicit=task.selection_explicit)
        if reason is not None:
            mode_label = "delete" if mode == "delete" else "in-place"
            report_failure(
                task.src,
                f"{mode_label} safety preflight",
                f"{reason}; run without --{mode_label} to keep the encoded MP4 alongside the source",
                progress_display=progress_display,
                label=label,
            )
            return None

    try:
        staging = _make_staging(task.dst, tmp_root)
    except RuntimeError as e:
        report_failure(
            task.src,
            "staging setup",
            str(e),
            progress_display=progress_display,
            label=label,
        )
        return None

    staged_mp4 = staging / task.dst.name
    cmd = build_cmd(
        task.src,
        staged_mp4,
        preset,
        task.info,
        hdr_policy,
        task.audio_streams,
        task.subtitle_streams,
        task.crop,
        destructive=mode != "plain",
    )
    if label is not None and label and progress_display:
        progress_display.start(label)
    elif label is not None and label:
        print(f"Start:  {task.src.name}")
    else:
        print(f"Output: {task.dst.name}")

    ok, err = run_encode(cmd, task.duration, label, progress_display)
    if not ok:
        report_failure(
            task.src,
            "ffmpeg encode",
            "ffmpeg exited with a non-zero status",
            stderr=err,
            progress_display=progress_display,
            label=label,
        )
        shutil.rmtree(staging, ignore_errors=True)
        return None

    if mode != "plain":
        structure_ok, structure_reason = _validate_output_structure(task, preset, staged_mp4)
        if not structure_ok:
            report_failure(
                task.src,
                "post-encode validation",
                f"encoded file failed structural validation; source kept: {structure_reason}",
                progress_display=progress_display,
                label=label,
            )
            shutil.rmtree(staging, ignore_errors=True)
            return None
        if mode == "delete":
            better, reason = _strictly_better_output(
                task.src,
                staged_mp4,
                selected_audio_count=len(task.audio_streams),
                selected_subtitle_codecs=[
                    stream.codec_name.lower() for stream in _mp4_subtitle_streams(task.subtitle_streams)
                ],
            )
            if not better:
                report_failure(
                    task.src,
                    "post-encode validation",
                    f"encoded file rejected; source kept: {reason}",
                    progress_display=progress_display,
                    label=label,
                )
                shutil.rmtree(staging, ignore_errors=True)
                return None

    sidecars_ok, sidecar_err, staged_sidecars = extract_subtitle_sidecars(
        task.src, task.dst, task.subtitle_streams, stage_dir=staging
    )
    if not sidecars_ok:
        report_failure(
            task.src,
            "subtitle sidecar extraction",
            "could not extract selected DVD/VobSub subtitles; source kept",
            stderr=sidecar_err,
            progress_display=progress_display,
            label=label,
        )
        shutil.rmtree(staging, ignore_errors=True)
        return None

    for artifact in (staged_mp4, *staged_sidecars):
        try:
            fsync_file(artifact)
        except OSError as e:
            report_failure(
                task.src,
                "sync",
                f"could not fsync staged output {artifact}: {e}; source kept",
                progress_display=progress_display,
                label=label,
            )
            shutil.rmtree(staging, ignore_errors=True)
            return None

    return staging, staged_mp4, staged_sidecars


def _sidecar_pairs(task: EncodeTask, staged_sidecars: list[Path]) -> list[tuple[Path, Path]]:
    return list(zip(staged_sidecars, _sidecar_final_paths(task), strict=True))


def _publish_batch(
    task: EncodeTask,
    staging: Path,
    staged_mp4: Path,
    staged_sidecars: list[Path],
    *,
    include_mp4: bool = True,
) -> tuple[list[tuple[Path, tuple[int, int]]] | None, str | None]:
    pairs = _sidecar_pairs(task, staged_sidecars)
    if include_mp4:
        pairs.append((staged_mp4, task.dst))
    try:
        published = publish_outputs(pairs)
        fsync_directory(task.dst.parent)
    except (OSError, RuntimeError) as e:
        return None, str(e)
    return published, None


def _source_identity_changed(task: EncodeTask) -> bool:
    if task.src_identity is None:
        return False
    try:
        current = task.src.stat()
    except OSError:
        return True
    return (current.st_dev, current.st_ino, current.st_mtime_ns, current.st_size) != task.src_identity


def _quarantine_source(task: EncodeTask) -> tuple[Path | None, str | None]:
    quarantine = task.src.with_name(
        f".{task.src.name}.replacing-{os.getpid()}-{time.monotonic_ns()}"
    )
    try:
        os.rename(task.src, quarantine)
    except OSError as e:
        return None, str(e)
    return quarantine, None


def _quarantine_verification(task: EncodeTask, quarantine: Path) -> str | None:
    if task.src_identity is None:
        return "the source identity could not be captured before encoding"
    try:
        current = quarantine.stat()
    except OSError as e:
        return f"the quarantined source could not be stat'ed: {e}"
    if (current.st_dev, current.st_ino, current.st_mtime_ns, current.st_size) != task.src_identity:
        return "the source changed while encoding"
    return None


def _restore_quarantine(quarantine: Path, src: Path) -> None:
    os.link(quarantine, src)
    try:
        quarantine.unlink()
    except OSError:
        pass


def _report_done(
    task: EncodeTask,
    staged_mp4: Path,
    staged_sidecars: list[Path],
    suffix: str,
    progress_display: ProgressDisplay | None,
    label: str | None,
    *,
    src_sz: int | None = None,
) -> None:
    if src_sz is None:
        try:
            src_sz = task.src.stat().st_size
        except OSError:
            src_sz = 0
    try:
        dst_sz = task.dst.stat().st_size
    except OSError:
        try:
            dst_sz = staged_mp4.stat().st_size
        except OSError:
            dst_sz = 0
    pct = (dst_sz - src_sz) / src_sz * 100 if src_sz else 0.0
    done = (
        f"Done:   {task.src.name}  {fmt_size(src_sz)} -> {fmt_size(dst_sz)}  "
        f"({'+' if pct >= 0 else ''}{pct:.1f}%)"
    )
    if suffix:
        done += f"  {suffix}"
    if staged_sidecars:
        names = ", ".join(path.name for path in _sidecar_final_paths(task))
        done += f"  subtitles: {names}"
    if label is not None and label and progress_display:
        progress_display.finish(label, done)
    else:
        print(done)


def encode_task(
    task: EncodeTask,
    preset: dict[str, Any],
    hdr_policy: str,
    progress_display: ProgressDisplay | None = None,
    label: str | None = None,
    delete_source: bool = False,
    in_place: bool = False,
    tmp_root: Path | None = None,
) -> bool:
    if delete_source:
        return encode_task_delete(task, preset, hdr_policy, progress_display, label, tmp_root)
    if in_place:
        return encode_task_in_place(task, preset, hdr_policy, progress_display, label, tmp_root)

    staged = _stage_encode(task, preset, hdr_policy, "plain", progress_display, label, None)
    if staged is None:
        return False
    staging, staged_mp4, staged_sidecars = staged
    _, publish_error = _publish_batch(task, staging, staged_mp4, staged_sidecars)
    if publish_error is not None:
        report_failure(
            task.src,
            "output publication",
            f"could not publish encoded output: {publish_error}",
            progress_display=progress_display,
            label=label,
        )
        shutil.rmtree(staging, ignore_errors=True)
        return False
    shutil.rmtree(staging, ignore_errors=True)
    _report_done(task, staged_mp4, staged_sidecars, "", progress_display, label)
    return True


def encode_task_delete(
    task: EncodeTask,
    preset: dict[str, Any],
    hdr_policy: str,
    progress_display: ProgressDisplay | None = None,
    label: str | None = None,
    tmp_root: Path | None = None,
) -> bool:
    staged = _stage_encode(task, preset, hdr_policy, "delete", progress_display, label, tmp_root)
    if staged is None:
        return False
    staging, staged_mp4, staged_sidecars = staged
    _, publish_error = _publish_batch(task, staging, staged_mp4, staged_sidecars)
    if publish_error is not None:
        report_failure(
            task.src,
            "output publication",
            f"could not publish encoded output; source kept: {publish_error}",
            progress_display=progress_display,
            label=label,
        )
        shutil.rmtree(staging, ignore_errors=True)
        return False
    src_sz: int | None = None
    try:
        src_sz = task.src.stat().st_size
    except OSError:
        pass
    quarantine, quarantine_error = _quarantine_source(task)
    if quarantine is None:
        report_failure(
            task.src,
            "source deletion",
            f"outputs published but the source could not be moved aside for verification: "
            f"{quarantine_error}; source kept at {task.src}",
            progress_display=progress_display,
            label=label,
        )
        shutil.rmtree(staging, ignore_errors=True)
        return False
    verification_failure = _quarantine_verification(task, quarantine)
    if verification_failure is not None:
        try:
            _restore_quarantine(quarantine, task.src)
        except OSError as e:
            report_failure(
                task.src,
                "source deletion",
                f"outputs published but {verification_failure} and the original "
                f"could not be put back: {e}; original preserved at {quarantine}",
                progress_display=progress_display,
                label=label,
            )
            shutil.rmtree(staging, ignore_errors=True)
            return False
        report_failure(
            task.src,
            "source deletion",
            f"outputs published but {verification_failure}; source kept in place",
            progress_display=progress_display,
            label=label,
        )
        shutil.rmtree(staging, ignore_errors=True)
        return False
    try:
        quarantine.unlink()
    except OSError as e:
        report_failure(
            task.src,
            "source deletion",
            f"outputs published but the original could not be removed: {e}; "
            f"original preserved at {quarantine}",
            progress_display=progress_display,
            label=label,
        )
        shutil.rmtree(staging, ignore_errors=True)
        return False
    try:
        fsync_directory(task.src.parent)
    except OSError:
        pass
    shutil.rmtree(staging, ignore_errors=True)
    _report_done(task, staged_mp4, staged_sidecars, "deleted source", progress_display, label, src_sz=src_sz)
    return True


def encode_task_in_place(
    task: EncodeTask,
    preset: dict[str, Any],
    hdr_policy: str,
    progress_display: ProgressDisplay | None = None,
    label: str | None = None,
    tmp_root: Path | None = None,
) -> bool:
    staged = _stage_encode(task, preset, hdr_policy, "in_place", progress_display, label, tmp_root)
    if staged is None:
        return False
    staging, staged_mp4, staged_sidecars = staged

    published_sidecars: list[tuple[Path, tuple[int, int]]] = []
    sidecars_error: str | None = None
    if staged_sidecars:
        try:
            published_sidecars = publish_outputs(_sidecar_pairs(task, staged_sidecars))
            fsync_directory(task.dst.parent)
        except (OSError, RuntimeError) as e:
            sidecars_error = str(e)
    if sidecars_error is not None:
        report_failure(
            task.src,
            "output publication",
            f"could not publish subtitle sidecars; source kept: {sidecars_error}",
            progress_display=progress_display,
            label=label,
        )
        shutil.rmtree(staging, ignore_errors=True)
        return False

    if _source_identity_changed(task):
        for output, identity in published_sidecars:
            remove_if_same_identity(output, identity)
        report_failure(
            task.src,
            "source replacement",
            f"source changed while encoding; refusing to replace it. Encoded file kept at {staged_mp4}",
            progress_display=progress_display,
            label=label,
        )
        return False

    src_sz: int | None = None
    try:
        src_sz = task.src.stat().st_size
    except OSError:
        pass
    quarantine, quarantine_error = _quarantine_source(task)
    if quarantine is None:
        for output, identity in published_sidecars:
            remove_if_same_identity(output, identity)
        report_failure(
            task.src,
            "source replacement",
            f"could not move the source aside for verification: {quarantine_error}; source kept at "
            f"{task.src}. Encoded file kept at {staged_mp4}",
            progress_display=progress_display,
            label=label,
        )
        return False
    verification_failure = _quarantine_verification(task, quarantine)
    if verification_failure is not None:
        try:
            _restore_quarantine(quarantine, task.src)
        except OSError as e:
            report_failure(
                task.src,
                "source replacement",
                f"{verification_failure} and the original could not be put back: {e}; "
                f"original preserved at {quarantine}. Encoded file kept at {staged_mp4}",
                progress_display=progress_display,
                label=label,
            )
            return False
        for output, identity in published_sidecars:
            remove_if_same_identity(output, identity)
        report_failure(
            task.src,
            "source replacement",
            f"{verification_failure}; refusing to replace it. Encoded file kept at {staged_mp4}",
            progress_display=progress_display,
            label=label,
        )
        return False
    try:
        atomic_replace(staged_mp4, task.dst)
    except OSError as e:
        try:
            _restore_quarantine(quarantine, task.src)
        except OSError as restore_error:
            report_failure(
                task.src,
                "final move",
                f"could not atomically replace {task.dst}: {e}; the original could not be put back "
                f"either ({restore_error}); original preserved at {quarantine}. Encoded file kept at {staged_mp4}",
                progress_display=progress_display,
                label=label,
            )
            return False
        for output, identity in published_sidecars:
            remove_if_same_identity(output, identity)
        report_failure(
            task.src,
            "final move",
            f"could not atomically replace {task.dst}: {e}; source restored. Encoded file kept at {staged_mp4}",
            progress_display=progress_display,
            label=label,
        )
        return False
    try:
        quarantine.unlink()
    except OSError as e:
        report_failure(
            task.src,
            "source replacement",
            f"replaced {task.dst} but the original could not be removed: {e}; "
            f"original preserved at {quarantine}",
            progress_display=progress_display,
            label=label,
        )
        shutil.rmtree(staging, ignore_errors=True)
        return False
    try:
        fsync_directory(task.src.parent)
    except OSError:
        pass
    shutil.rmtree(staging, ignore_errors=True)
    _report_done(task, staged_mp4, staged_sidecars, "replaced in place", progress_display, label, src_sz=src_sz)
    return True


def live_progress_enabled(mode: str) -> bool:
    if mode == "live":
        return True
    if mode == "plain":
        return False
    return bool(sys.stdout.isatty())


def run_tasks(
    tasks: list[EncodeTask],
    preset: dict[str, Any],
    hdr_policy: str,
    progress_mode: str,
    delete_source: bool,
    in_place: bool,
    tmp_root: Path | None,
) -> bool:
    progress_display = ProgressDisplay(live_progress_enabled(progress_mode))
    ok = True
    try:
        for task in tasks:
            ok = (
                encode_task(task, preset, hdr_policy, progress_display, task.src.name, delete_source, in_place, tmp_root)
                and ok
            )
    finally:
        progress_display.close()
    return ok


def run_from_args(args: argparse.Namespace) -> None:
    delete = bool(getattr(args, "delete", False))
    in_place = bool(getattr(args, "in_place", False))
    if delete and in_place:
        raise ValueError("--delete cannot be combined with --in-place")
    if delete and args.yes:
        raise ValueError("--delete cannot be combined with --yes")
    if in_place and args.yes:
        raise ValueError("--in-place cannot be combined with --yes")
    if args.tmp_dir and not (delete or in_place):
        raise ValueError("--tmp-dir requires --delete or --in-place")
    if args.tmp_dir and not args.tmp_dir.is_dir():
        raise ValueError(f"--tmp-dir is not a directory: {args.tmp_dir}")

    preset = PRESETS[args.preset]
    sources = collect_sources(args.paths)
    if not sources:
        sys.exit("No input files found.")

    print(f"Preset: {args.preset} — {preset['desc']}")

    tasks = [
        task
        for src in sources
        if (task := prepare_task(args.preset, src, args.hdr_policy, args.yes, no_crop=args.no_crop, in_place=in_place, delete_source=delete))
    ]
    _validate_batch_manifest(tasks)
    if not tasks:
        print("No files to encode.")
        return

    file_label = "file" if len(tasks) == 1 else "files"
    print(f"Queue: {len(tasks)} {file_label}")

    if not run_tasks(tasks, preset, args.hdr_policy, args.progress, delete, in_place, args.tmp_dir):
        sys.exit("One or more encodes failed.")


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        description="Encode files with Apple-friendly HEVC/AAC presets.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("preset", choices=PRESETS.keys())
    parser.add_argument("paths", nargs="+", type=Path)
    parser.add_argument(
        "--hdr-policy",
        choices=("abort", "retag", "tonemap"),
        default="abort",
        help="how to handle HDR-tagged sources",
    )
    parser.add_argument(
        "--no-crop",
        action="store_true",
        help="disable automatic black-border detection and cropping",
    )
    parser.add_argument(
        "-y",
        "--yes",
        action="store_true",
        help="force encoding sources that would otherwise be skipped as already decent",
    )
    parser.add_argument(
        "--delete",
        action="store_true",
        help="encode to a temporary directory, then delete the source only if the output probes strictly better",
    )
    parser.add_argument(
        "--in-place",
        dest="in_place",
        action="store_true",
        help="encode to a temporary file and replace the source MP4 in place on successful encode, preserving the original path",
    )
    parser.add_argument(
        "--tmp-dir",
        type=Path,
        help="scratch directory for --delete/--in-place staging; must be on the same filesystem as each destination (defaults to destination-local staging)",
    )
    parser.add_argument(
        "--progress",
        choices=("auto", "live", "plain"),
        default="auto",
        help="progress renderer; live forces ANSI in-place updates",
    )
    args = parser.parse_args(argv)
    try:
        run_from_args(args)
    except ValueError as e:
        parser.error(str(e))


if __name__ == "__main__":
    main()
