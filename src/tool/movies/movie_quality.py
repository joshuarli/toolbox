import json
import math
import os
import re
import shutil
import statistics
import subprocess
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import BinaryIO

from tool.movies.probe import HDR_TRANSFERS, ProbeStream, ffprobe, parse_fps

VIDEO_ENCODER = ["-c:v", "hevc_videotoolbox", "-allow_sw", "0", "-profile:v", "main10", "-pix_fmt", "p010le", "-tag:v", "hvc1"]
FFMPEG = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y"]
QUALITIES = (48, 62, 76, 88, 95, 100)
FULL_ATTEMPTS = 2
COLOR_FLAGS = {
    "color_space": "-colorspace",
    "color_primaries": "-color_primaries",
    "color_transfer": "-color_trc",
    "color_range": "-color_range",
}
UNSPECIFIED = {"", "unknown", "unspecified", "reserved"}


def accepts_size(source_size: int, output_size: int) -> bool:
    return output_size * 10 <= source_size * 9


def run(command: list[str], directory: Path | None = None, *, output: BinaryIO | None = None) -> str:
    result = subprocess.run(
        command, cwd=directory, stdout=output or subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False,
    )
    if result.returncode:
        raise RuntimeError(f"{command[0]}: {result.stderr.strip() or f'exit {result.returncode}'}")
    return result.stderr if output is not None else result.stdout


@dataclass(frozen=True)
class Fidelity:
    mean: float
    fifth_percentile: float

    @classmethod
    def from_frames(cls, values: list[float]) -> Fidelity:
        if not values or any(not math.isfinite(value) for value in values):
            raise RuntimeError("VMAF did not produce finite frame scores")
        ordered = sorted(values)
        return cls(statistics.fmean(values), ordered[math.ceil(len(ordered) * 0.05) - 1])

    @property
    def qualifies(self) -> bool:
        return self.mean >= 95 and self.fifth_percentile >= 90


@dataclass(frozen=True)
class Candidate:
    quality: int
    size: int
    fidelity: Fidelity


def search(evaluate: Callable[[int], Candidate]) -> list[Candidate]:
    candidates = [evaluate(quality) for quality in QUALITIES]
    return sorted(
        (candidate for candidate in candidates if candidate.fidelity.qualifies),
        key=lambda candidate: (candidate.size, -candidate.fidelity.mean, -candidate.fidelity.fifth_percentile),
    )


def fps(video: ProbeStream) -> float:
    return parse_fps(video.avg_frame_rate) or parse_fps(video.r_frame_rate)


def deinterlace(video: ProbeStream) -> bool:
    return video.field_order in {"tt", "bb", "tb", "bt"}


def video_filter(video: ProbeStream, pixel_format: str) -> str:
    filters = ["bwdif=mode=send_frame:deint=interlaced"] if deinterlace(video) else []
    filters.append(f"format={pixel_format}")
    return ",".join(filters)


def color_tags(video: ProbeStream) -> dict[str, str]:
    return {
        field: str(video.get(field))
        for field in COLOR_FLAGS
        if str(video.get(field)) not in UNSPECIFIED
    }


def color_args(video: ProbeStream) -> list[str]:
    return [part for field, tag in color_tags(video).items() for part in (COLOR_FLAGS[field], tag)]


@dataclass(frozen=True)
class Scene:
    start: float
    frames: int


def scenes(duration: float, cadence: float) -> tuple[list[Scene], list[Scene]]:
    frames = math.floor(duration * cadence + 0.001)
    if frames < 4:
        raise RuntimeError("not enough frames for disjoint quality samples")
    count = min(8, frames // 4)
    span = frames / (count * 2)
    length = max(1, min(int(cadence / 2), int(span / 2)))
    windows = [Scene((index * span + (span - length) / 2) / cadence, length) for index in range(count * 2)]
    return windows[::2], windows[1::2]


@dataclass(frozen=True)
class Model:
    name: str
    path: Path | None = None
    hdr: bool = False

    @classmethod
    def select(cls, video: ProbeStream, directories: tuple[Path, ...] | None = None) -> Model:
        if directories is None:
            roots = [Path("/usr/local"), Path("/usr")]
            if (executable := shutil.which("vmaf")) is not None:
                roots.insert(0, Path(executable).resolve().parents[1])
            directories = tuple(root / "share/libvmaf/model" for root in roots)
        hdr = video.color_transfer in HDR_TRANSFERS
        uhd = video.width >= 2560 or video.height > 1440
        hfr = fps(video) >= 48
        prefix = "hdr_vmaf_v" if hdr else "vmaf_v"
        suffix = "_1d5h_2160" if uhd else "_3d0h"
        for variant in (("_hfr", "") if hfr else ("",)):
            choices = []
            for root in directories:
                for path in root.glob(f"{prefix}*{variant}/{prefix}*{variant}{suffix}.json"):
                    version = re.fullmatch(rf"{prefix}(1\.\d+\.\d+){variant}", path.parent.name)
                    if version is not None and path.stem == f"{path.parent.name}{suffix}":
                        choices.append((tuple(int(part) for part in version[1].split(".")), path))
            if choices:
                path = max(choices, key=lambda choice: choice[0])[1]
                return cls(path.stem, path, hdr)
        if hdr:
            raise RuntimeError("no installed HDR VMAF v1 model for this resolution; cannot verify HDR fidelity")
        return cls("vmaf_4k_v0.6.1" if uhd else "vmaf_v0.6.1")


@dataclass(frozen=True)
class Reel:
    path: Path
    video: ProbeStream
    timestamps: tuple[float, ...]

    def input_args(self) -> list[str]:
        return [
            "-f", "rawvideo", "-pixel_format", "yuv420p10le", "-video_size", f"{self.video.width}x{self.video.height}",
            "-framerate", f"{fps(self.video):.8f}", *color_args(self.video), "-i", str(self.path),
        ]


def reel(source: Path, video: ProbeStream, windows: list[Scene], directory: Path, name: str) -> Reel:
    timestamps = []
    joined = directory / f"{name}.yuv"
    with joined.open("wb") as output:
        for scene in windows:
            log = run([
                *FFMPEG, "-loglevel", "info", "-ss", f"{scene.start:.6f}", "-noautorotate", "-i", str(source),
                "-map", f"0:{video.index}", "-vf", video_filter(video, "yuv420p10le") + ",showinfo=checksum=0",
                "-frames:v", str(scene.frames), "-fps_mode", "passthrough", "-enc_time_base", "demux",
                "-threads:v", "1", "-f", "rawvideo", "-",
            ], output=output)
            scene_times = re.findall(r"pts_time:([^\s]+)", log)[:scene.frames]
            if len(scene_times) != scene.frames:
                raise RuntimeError(f"could not sample {scene.frames} frames at {scene.start:.3f}s in {source}")
            timestamps.extend(float(value) for value in scene_times)
    return Reel(joined, video, tuple(timestamps))


def hdr_score(distorted: Reel, reference: Reel, model: Path, directory: Path, threads: int) -> None:
    dis_video = distorted.video
    ref_video = reference.video
    if dis_video.color_transfer not in HDR_TRANSFERS:
        raise RuntimeError("HDR fidelity requires two HDR inputs")
    command = [
        "vmaf", "--reference", str(reference.path), "--distorted", str(distorted.path),
        "--width", str(ref_video.width), "--height", str(ref_video.height), "--pixel_format", "420", "--bitdepth", "10",
        "--json", "--output", str(directory / "vmaf.json"), "--model", f"path={model}", "--threads", str(threads),
    ]
    for suffix, video in (("ref", ref_video), ("dist", dis_video)):
        command += [
            f"--color_range_{suffix}", {"tv": "limited", "pc": "full"}.get(video.color_range, video.color_range),
            f"--color_primaries_{suffix}", video.color_primaries, f"--color_trc_{suffix}", video.color_transfer,
            f"--color_matrix_{suffix}", video.color_space,
        ]
    run(command)


def score(distorted: Reel, reference: Reel, model: Model, directory: Path) -> Fidelity:
    threads = min(8, os.cpu_count() or 1)
    if model.hdr and model.path is not None:
        hdr_score(distorted, reference, model.path, directory, threads)
    else:
        if model.path is not None:
            shutil.copyfile(model.path, directory / "model.json")
        model_option = "path=model.json" if model.path is not None else f"version={model.name}"
        filtergraph = (
            "[0:v]format=yuv420p10le,settb=1/1000,setpts=N[d];"
            "[1:v]format=yuv420p10le,settb=1/1000,setpts=N[r];"
            f"[d][r]libvmaf=model={model_option}:log_fmt=json:log_path=vmaf.json:"
            f"n_threads={threads}:eof_action=endall:shortest=1:repeatlast=0"
        )
        run([*FFMPEG, *distorted.input_args(), *reference.input_args(), "-filter_complex", filtergraph, "-f", "null", "-"], directory)
    values = json.loads((directory / "vmaf.json").read_text())["frames"]
    frames = len(reference.timestamps)
    if len(values) != frames:
        raise RuntimeError(f"VMAF compared {len(values)} frames, expected {frames}; samples do not align")
    return Fidelity.from_frames([float(frame["metrics"]["vmaf"]) for frame in values])


def evaluate_candidate(reference: Reel, model: Model, directory: Path, quality: int) -> Candidate:
    candidate = directory / "candidate.mp4"
    run([
        *FFMPEG, *reference.input_args(), *VIDEO_ENCODER, "-q:v", str(quality), *color_args(reference.video),
        "-fps_mode", "passthrough", "-video_track_timescale", "90000", str(candidate),
    ])
    video_bytes = run([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=size",
        "-of", "csv=p=0", str(candidate),
    ])
    video = ffprobe(candidate).first_video if model.hdr else reference.video
    if video is None:
        raise RuntimeError("sample encoder produced no video")
    raw = directory / "decoded-candidate.yuv"
    run([
        *FFMPEG, "-i", str(candidate), "-map", "0:v:0", "-pix_fmt", "yuv420p10le",
        "-fps_mode", "passthrough", "-threads:v", "1", "-f", "rawvideo", str(raw),
    ])
    if raw.stat().st_size != reference.path.stat().st_size:
        raise RuntimeError("sample encoder changed the frame count")
    distorted = Reel(raw, video, reference.timestamps)
    fidelity = score(distorted, reference, model, directory)
    raw.unlink()
    return Candidate(quality, sum(int(size) for size in video_bytes.splitlines()), fidelity)


def score_reels(distorted: Reel, reference: Reel, model: Model, directory: Path) -> Fidelity:
    if len(distorted.timestamps) != len(reference.timestamps) or any(
        abs(actual - expected) > 0.002
        for actual, expected in zip(distorted.timestamps, reference.timestamps, strict=True)
    ):
        raise RuntimeError("sample presentation timestamps do not align")
    return score(distorted, reference, model, directory)


def compare_samples(
    source: Path, source_video: ProbeStream, output: Path, output_video: ProbeStream,
    duration: float, directory: Path,
) -> tuple[Model, int, Fidelity]:
    if (
        (source_video.width, source_video.height) != (output_video.width, output_video.height)
        or not math.isclose(fps(source_video), fps(output_video), rel_tol=0.002)
        or any(color_tags(output_video).get(field) != value for field, value in color_tags(source_video).items())
    ):
        raise RuntimeError("cannot compare different video resolutions, cadences or color tags")
    model = Model.select(source_video)
    search_scenes, holdout_scenes = scenes(duration, fps(source_video))
    windows = sorted(search_scenes + holdout_scenes, key=lambda scene: scene.start)
    reference = reel(source, source_video, windows, directory, "reference")
    distorted = reel(output, output_video, windows, directory, "distorted")
    return model, len(reference.timestamps), score_reels(distorted, reference, model, directory)
