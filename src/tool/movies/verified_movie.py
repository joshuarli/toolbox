import hashlib
import json
import math
import os
import subprocess
import sys
import tempfile
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

from tool.movies import movie_quality as quality
from tool.movies import probe
from tool.movies.encode import collect_sources
from tool.movies.publish import (
    atomic_replace,
    fsync_directory,
    fsync_file,
    publish_outputs,
    remove_if_same_identity,
    source_identity,
)

OPTIMIZER_TAG = "toolbox_optimizer"
PROVENANCE_VERSION = 2
OPTIMIZE_POLICY_ID = "vmaf-95-90-savings-10"
CONVERT_POLICY_ID = "vmaf-95-90-growth-2.5x"
LEGACY_OPTIMIZER_POLICY = "vmaf-95-90-savings-10-v1"
AAC_COPY_PROFILES = {"LC", "HE-AAC", "HE-AACv2"}
AUDIO_COPY_CODECS = {"ac3", "eac3", "alac", "mp3"}


@dataclass(frozen=True)
class Movie:
    path: Path
    info: probe.ProbeInfo
    video: probe.ProbeStream

    @classmethod
    def read(cls, path: Path) -> Movie:
        info = probe.ffprobe(path)
        video = info.first_video
        if video is None:
            raise RuntimeError("no video track")
        return cls(path, info, video)

    @property
    def duration(self) -> float:
        return duration(self.video) or self.info.format.duration

    @property
    def delivery_video(self) -> bool:
        return (
            "mp4" in str(self.info.format.get("format_name")).split(",")
            and str(self.info.format.raw.get("tags", {}).get("major_brand")) != "qt  "
            and self.video.codec_name == "hevc"
            and self.video.profile == "Main 10"
            and self.video.pix_fmt == "yuv420p10le"
            and self.video.get("codec_tag_string") == "hvc1"
            and not quality.deinterlace(self.video)
        )

    @property
    def delivery(self) -> bool:
        return (
            self.delivery_video
            and all(
                track.index == self.video.index or track.codec_type in {"audio", "subtitle"} or self.is_chapter_track(track)
                for track in self.info.streams
            )
            and all(copy_audio(track) for track in self.info.audio_streams)
            and all(track.codec_name == "mov_text" for track in self.info.subtitle_streams)
        )

    def is_chapter_track(self, track: probe.ProbeStream) -> bool:
        return (
            bool(self.info.raw.get("chapters"))
            and track.codec_type == "data" and track.codec_name == "bin_data"
            and track.get("codec_tag_string") == "text"
            and track.tags.get("handler_name") in {"SubtitleHandler", "ChapterHandler"}
        )

    @property
    def chapters(self) -> list[tuple[float, float, str]]:
        return [
            (float(chapter["start_time"]), float(chapter["end_time"]), str(chapter.get("tags", {}).get("title", "")))
            for chapter in self.info.raw.get("chapters", [])
        ]


def duration(stream: probe.ProbeStream) -> float:
    value = stream.get("duration") or stream.tags.get("DURATION")
    if value in (None, "N/A"):
        return 0.0
    parts = str(value).split(":")
    if len(parts) == 3:
        return int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2])
    return float(parts[0])


def copy_audio(track: probe.ProbeStream) -> bool:
    return track.codec_name in AUDIO_COPY_CODECS or (track.codec_name == "aac" and track.profile in AAC_COPY_PROFILES)


def model_digest(model: quality.Model) -> str:
    if model.path is None:
        return "builtin"
    digest = hashlib.sha256()
    with model.path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()[:16]


def provenance(policy: str, model: quality.Model, detail: str) -> str:
    return (
        f"v{PROVENANCE_VERSION} policy={policy} model={model.name} "
        f"digest={model_digest(model)} detail={detail}"
    )


def provenance_status(raw: object, policy: str) -> str:
    if not isinstance(raw, str) or not raw.strip():
        return "absent"
    fields = dict(part.split("=", 1) for part in raw.split() if "=" in part)
    if raw.startswith(f"v{PROVENANCE_VERSION} ") and fields.get("policy") == policy:
        return "current"
    return "stale"


def hardware_decoder(directory: Path) -> Path:
    if sys.platform != "darwin":
        raise RuntimeError("Apple VideoToolbox requires macOS")
    helper = directory / "hardware-decode"
    if not helper.is_file():
        quality.run([
            "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
            str(Path(__file__).parent.parent / "movies_xsh" / "hardware_decode.swift"), "-o", str(helper),
        ])
    return helper


def hardware_decode(path: Path, directory: Path) -> None:
    quality.run([str(hardware_decoder(directory)), str(path)])


def display_metadata(video: probe.ProbeStream) -> list[object]:
    return [
        data for data in video.raw.get("side_data_list", [])
        if data.get("side_data_type") in {"Display Matrix", "Stereo 3D", "Spherical Mapping", "ICC profile"}
    ]


def color_metadata(movie: Movie) -> list[dict[str, object]]:
    if movie.video.color_transfer not in probe.HDR_TRANSFERS:
        return []
    window = 32 / max(quality.fps(movie.video), 1)
    positions = [0.0]
    if movie.duration > 3 * window:
        positions += [movie.duration / 2, max(0.0, movie.duration - window)]
    frames = []
    for position in positions:
        frames += json.loads(quality.run([
            "ffprobe", "-v", "error", "-select_streams", str(movie.video.index),
            "-read_intervals", f"{position:.6f}%+#32",
            "-show_frames", "-show_entries", "frame=side_data_list", "-of", "json", str(movie.path),
        ]))["frames"]
    types = {"Mastering display metadata", "Content light level metadata"}
    unique = {}
    for data in (item for frame in frames for item in frame.get("side_data_list", [])):
        kind = data.get("side_data_type", "")
        if "2094" in kind or "Dolby Vision" in kind:
            raise RuntimeError(f"cannot preserve dynamic HDR metadata: {kind}")
        if kind in types:
            unique[json.dumps(data, sort_keys=True)] = data
    return [unique[key] for key in sorted(unique)]


def streams_for(movie: Movie) -> tuple[list[probe.ProbeStream], list[probe.ProbeStream]]:
    embedded: list[probe.ProbeStream] = []
    external: list[probe.ProbeStream] = []
    for track in movie.info.streams:
        if track.index == movie.video.index or track.codec_type == "audio" or movie.is_chapter_track(track):
            continue
        if track.codec_type == "subtitle" and track.codec_name == "mov_text":
            embedded.append(track)
        elif track.codec_type in {"subtitle", "attachment"}:
            external.append(track)
        else:
            raise RuntimeError(f"cannot preserve track {track.index} ({track.codec_type}/{track.codec_name})")
    return embedded, external


def remuxable_video(video: probe.ProbeStream) -> bool:
    return (
        video.codec_name == "hevc"
        and video.profile == "Main 10"
        and video.pix_fmt in {"yuv420p10le", "p010le"}
        and not quality.deinterlace(video)
    )


def encode_full(
    movie: Movie, embedded: list[probe.ProbeStream], chosen: int, output: Path,
    *, optimize: bool, marker: str, copy_video: bool = False,
) -> None:
    video = movie.video
    command = [*quality.FFMPEG, "-noautorotate", "-i", str(movie.path), "-map", f"0:{video.index}"]
    if copy_video:
        command += ["-c:v", "copy", "-tag:v", "hvc1", *quality.color_args(video)]
    else:
        command += [
            *quality.VIDEO_ENCODER, "-q:v", str(chosen), "-vf", quality.video_filter(video, "p010le"),
            "-fps_mode", "passthrough", "-enc_time_base:v", "demux", "-video_track_timescale", "90000",
            *quality.color_args(video),
        ]
    if optimize:
        command += quality.OPTIMIZER_SPEED
    if video.color_transfer == "arib-std-b67":
        command += ["-bsf:v", "dovi_rpu=strip=1"]
    for index, track in enumerate(movie.info.audio_streams):
        command += ["-map", f"0:{track.index}", f"-c:a:{index}", "copy" if copy_audio(track) else "aac_at"]
        if not copy_audio(track):
            command += [f"-b:a:{index}", probe.target_audio_bitrate(track.channels, track.bit_rate // 1000)]
        command += [f"-disposition:a:{index}", disposition(track)]
    for index, track in enumerate(embedded):
        command += ["-map", f"0:{track.index}", f"-c:s:{index}", "copy", f"-disposition:s:{index}", disposition(track)]
    command += [
        "-map_chapters", "0", "-metadata", f"{OPTIMIZER_TAG}={marker}",
        "-movflags", "+faststart+use_metadata_tags", str(output),
    ]
    quality.run(command)


def disposition(track: probe.ProbeStream) -> str:
    return "+".join(key for key, set_flag in track.disposition.items() if set_flag) or "0"


def language(track: probe.ProbeStream) -> str:
    return str(track.tags.get("language", "und")).lower()


def validate_tracks(expected: list[tuple[probe.ProbeStream, str]], actual: list[probe.ProbeStream]) -> None:
    if len(expected) != len(actual):
        raise RuntimeError(f"output has {len(actual)} tracks, expected {len(expected)}")
    for (source, codec), output in zip(expected, actual, strict=True):
        if (
            (output.codec_type, output.codec_name, language(output), output.channels)
            != (source.codec_type, codec, language(source), source.channels)
            or (output.get("extradata_size") != source.get("extradata_size") and source.codec_type == "attachment")
        ):
            raise RuntimeError(f"output did not preserve track {source.index} ({source.codec_type}/{codec}/{language(source)})")
        if source.channel_layout and output.channel_layout != source.channel_layout:
            raise RuntimeError(f"output changed channel layout of track {source.index}")
        if any(not output.disposition.get(key) for key, flag in source.disposition.items() if flag):
            raise RuntimeError(f"output did not preserve disposition of track {source.index}")
        if (original := duration(source)) and (encoded := duration(output)) and abs(original - encoded) > 0.15:
            raise RuntimeError(f"output did not preserve duration of track {source.index}")


def presentation_times(movie: Movie) -> list[float]:
    packets = quality.run([
        "ffprobe", "-v", "error", "-select_streams", str(movie.video.index), "-show_entries", "packet=pts_time",
        "-of", "csv=p=0", str(movie.path),
    ])
    times = sorted(float(row.split(",", 1)[0]) for row in packets.splitlines() if row and not row.startswith("N/A"))
    if not times:
        raise RuntimeError(f"no video presentation timestamps: {movie.path}")
    start = times[0]
    return [timestamp - start for timestamp in times]


def first_packet_pts(path: Path, index: int) -> float:
    packets = quality.run([
        "ffprobe", "-v", "error", "-select_streams", str(index),
        "-show_entries", "packet=pts_time", "-of", "csv=p=0", "-read_intervals", "%+#16", str(path),
    ])
    for row in packets.splitlines():
        if row and not row.startswith("N/A"):
            return float(row.split(",", 1)[0])
    raise RuntimeError(f"no packets for track {index}: {path}")


def av_offset(info: probe.ProbeInfo, path: Path, video_index: int) -> float | None:
    audio = next(iter(info.audio_streams), None)
    if audio is None:
        return None
    return first_packet_pts(path, audio.index) - first_packet_pts(path, video_index)


def validate(movie: Movie, output: Movie, embedded: list[probe.ProbeStream], directory: Path) -> None:
    if not output.delivery:
        raise RuntimeError("output is not HEVC Main 10 hvc1 MP4 with supported tracks")
    validate_tracks([(track, "mov_text") for track in embedded], output.info.subtitle_streams)
    validate_preserved(movie, output, directory)


def validate_preserved(movie: Movie, output: Movie, directory: Path) -> None:
    source, encoded = movie.video, output.video
    if (source.width, source.height) != (encoded.width, encoded.height):
        raise RuntimeError("output changed video resolution")
    if source.get("sample_aspect_ratio", "1:1") != encoded.get("sample_aspect_ratio", "1:1"):
        raise RuntimeError("output changed video sample aspect ratio")
    if not math.isclose(quality.fps(source), quality.fps(encoded), rel_tol=0.002):
        raise RuntimeError("output changed video cadence")
    if not math.isclose(movie.duration, output.duration, abs_tol=max(0.1, 2 / quality.fps(source))):
        raise RuntimeError("output changed video duration")
    if (
        any(
            {"color_range": "tv", **quality.color_tags(encoded)}.get(field) != value
            for field, value in {"color_range": "tv", **quality.color_tags(source)}.items()
        )
        or display_metadata(source) != display_metadata(encoded)
        or color_metadata(movie) != color_metadata(output)
    ):
        raise RuntimeError("output changed video color or display metadata")
    validate_tracks(
        [(track, track.codec_name if copy_audio(track) else "aac") for track in movie.info.audio_streams],
        output.info.audio_streams,
    )
    original_chapters, encoded_chapters = movie.chapters, output.chapters
    if len(original_chapters) != len(encoded_chapters) or any(
        abs(start - encoded_start) > 0.002 or abs(end - encoded_end) > 0.002 or title != encoded_title
        for (start, end, title), (encoded_start, encoded_end, encoded_title)
        in zip(original_chapters, encoded_chapters, strict=True)
    ):
        raise RuntimeError("output did not preserve chapters")
    original_times, encoded_times = presentation_times(movie), presentation_times(output)
    if len(original_times) != len(encoded_times) or any(
        abs(original - final) > 0.002
        for original, final in zip(original_times, encoded_times, strict=True)
    ):
        raise RuntimeError("output changed the video frame count or presentation timestamps")
    source_offset = av_offset(movie.info, movie.path, movie.video.index)
    output_offset = av_offset(output.info, output.path, output.video.index)
    if (
        source_offset is not None and output_offset is not None
        and abs(source_offset - output_offset) > 0.05
    ):
        raise RuntimeError("output changed audio/video synchronization")
    hardware_decode(output.path, directory)
    quality.run([
        *quality.FFMPEG, "-hwaccel", "videotoolbox", "-hwaccel_output_format", "videotoolbox_vld",
        "-i", str(output.path), "-map", "0:v", "-map", "0:a?", "-f", "null", "-",
    ])


def encode_sidecar(movie: Movie, external: list[probe.ProbeStream], sidecar: Path) -> None:
    command = [*quality.FFMPEG, "-i", str(movie.path)]
    for track in external:
        command += ["-map", f"0:{track.index}"]
    quality.run([*command, "-map_chapters", "-1", "-c", "copy", "-f", "matroska", str(sidecar)])
    validate_tracks([(track, track.codec_name) for track in external], probe.ffprobe(sidecar).streams)


def attempt_qualifying(
    movie: Movie, directory: Path, output: Path, embedded: list[probe.ProbeStream],
    source_size: int, external_size: int, *,
    optimize: bool, accept: Callable[[int, int], bool], attempt_note: str, final_note: str,
) -> bool:
    model = quality.Model.select(movie.video)
    search_scenes, holdout_scenes = quality.scenes(movie.duration, quality.fps(movie.video))
    with tempfile.TemporaryDirectory(prefix="search-", dir=directory) as workspace:
        search_dir = Path(workspace)
        search_reference = quality.reel(movie.path, movie.video, search_scenes, search_dir, "search")
        settings = quality.search(
            lambda parameter: quality.encode_candidate(search_reference, search_dir, parameter),
            lambda candidate: quality.evaluate_candidate(search_reference, model, candidate),
        )
    if not settings:
        print(f"{movie.path}: no sampled setting met the VMAF policy ({model.name}); kept original")
        return False
    policy = OPTIMIZE_POLICY_ID if optimize else CONVERT_POLICY_ID

    def attempt_marker(setting: int) -> str:
        frames = search_scenes[0].frames if search_scenes else 0
        return provenance(policy, model, f"q{setting}-scenes{len(search_scenes)}x{frames}")

    with ThreadPoolExecutor(max_workers=1) as pool:
        holdout = pool.submit(quality.reel, movie.path, movie.video, holdout_scenes, directory, "holdout")
        encode_full(movie, embedded, settings[0], output, optimize=optimize, marker=attempt_marker(settings[0]))
        reference = holdout.result()
    for attempt, setting in enumerate(settings):
        if attempt:
            encode_full(movie, embedded, setting, output, optimize=optimize, marker=attempt_marker(setting))
        output_size = output.stat().st_size + external_size
        if not accept(source_size, output_size):
            print(f"{movie.path}: q={setting} {attempt_note}; trying next qualifying setting if available")
            continue
        encoded = Movie.read(output)
        distorted = quality.reel(output, encoded.video, holdout_scenes, directory, "actual")
        fidelity = quality.score_reels(distorted, reference, model, directory)
        distorted.path.unlink()
        print(
            f"{movie.path}: q={setting}, {model.name} holdout mean={fidelity.mean:.2f}, "
            f"p5={fidelity.fifth_percentile:.2f}, savings={(1 - output_size / source_size):.1%}"
        )
        if fidelity.qualifies:
            return True
    print(f"{movie.path}: no final encode {final_note}; kept original")
    return False


def optimize_file(
    movie: Movie, directory: Path, output: Path, embedded: list[probe.ProbeStream],
    external_size: int, source_size: int,
) -> bool:
    return attempt_qualifying(
        movie, directory, output, embedded, source_size, external_size, optimize=True,
        accept=quality.accepts_size, attempt_note="did not save 10%", final_note="met both gates",
    )


def convert_file(
    movie: Movie, directory: Path, output: Path, embedded: list[probe.ProbeStream],
    external_size: int, source_size: int,
) -> bool:
    if remuxable_video(movie.video):
        model = quality.Model.select(movie.video)
        encode_full(
            movie, embedded, 0, output, optimize=False,
            marker=provenance(CONVERT_POLICY_ID, model, "copy"), copy_video=True,
        )
        print(f"{movie.path}: video stream-copied; fidelity trivially preserved")
        return True
    return attempt_qualifying(
        movie, directory, output, embedded, source_size, external_size, optimize=False,
        accept=quality.within_growth_ceiling,
        attempt_note=f"grew past {quality.CONVERT_GROWTH_CEILING}× the source",
        final_note="met the fidelity gate within the growth ceiling",
    )


def process(path: Path, helper_dir: Path, *, optimize: bool, in_place: bool) -> None:
    if in_place and (path.is_symlink() or path.suffix.lower() != ".mp4"):
        print(f"{path}: in-place requires a regular .mp4 path; kept original")
        return
    path = path.resolve()
    identity = source_identity(path)
    movie = Movie.read(path)
    tags = movie.info.format.raw.get("tags", {})
    status = provenance_status(
        tags.get(OPTIMIZER_TAG), OPTIMIZE_POLICY_ID if optimize else CONVERT_POLICY_ID,
    )
    if movie.delivery and (status == "current" or not optimize):
        hardware_decode(path, helper_dir)
        print(f"{path}: already {'optimized' if optimize else 'in delivery format'}")
        return
    if movie.delivery and status == "stale":
        print(f"{path}: prior policy {tags.get(OPTIMIZER_TAG)}; kept original")
        return
    suffix = "optimized" if optimize else "converted"
    destination = path if in_place else path.with_name(f"{path.stem}-{suffix}.mp4")
    if not in_place and os.path.lexists(destination):
        print(f"{path}: destination exists; kept original: {destination}")
        return
    if (
        quality.fps(movie.video) <= 0
        or not math.isfinite(movie.duration)
        or movie.duration <= 0
        or movie.video.pix_fmt not in {"yuv420p", "yuvj420p", "yuv420p10le", "p010le", "nv12"}
    ):
        raise RuntimeError("source needs a known cadence, duration and 8- or 10-bit 4:2:0 video")
    if any("DOVI" in str(item.get("side_data_type")) for item in movie.video.raw.get("side_data_list", [])):
        raise RuntimeError("cannot preserve Dolby Vision")
    embedded, external = streams_for(movie)
    with tempfile.TemporaryDirectory(prefix=".movie-", dir=path.parent) as workspace:
        directory = Path(workspace)
        staged = directory / destination.name
        pairs: list[tuple[Path, Path]] = []
        sidecar_size = 0
        if external:
            sidecar = staged.with_suffix(".mks")
            encode_sidecar(movie, external, sidecar)
            sidecar_size = sidecar.stat().st_size
            pairs.append((sidecar, destination.with_suffix(".mks")))
        if optimize:
            if not optimize_file(movie, directory, staged, embedded, sidecar_size, identity[3]):
                return
        elif not convert_file(movie, directory, staged, embedded, sidecar_size, identity[3]):
            return
        validate(movie, Movie.read(staged), embedded, helper_dir)
        if source_identity(path) != identity:
            raise RuntimeError("source changed before publication")
        if not in_place:
            pairs.append((staged, destination))
        for artifact, _ in pairs:
            fsync_file(artifact)
        published = publish_outputs(pairs)
        if in_place:
            try:
                if published:
                    fsync_directory(path.parent)
                atomic_replace(staged, destination, identity)
            except OSError:
                for artifact, inode in reversed(published):
                    remove_if_same_identity(artifact, inode)
                raise
        fsync_directory(path.parent)
    print(f"{path}: wrote {destination}" + (f" and {destination.with_suffix('.mks')}" if external else ""))


def process_paths(paths: list[Path], *, optimize: bool, in_place: bool = False) -> None:
    sources = collect_sources(paths)
    if not sources:
        raise SystemExit("No input files found.")
    failed = False
    with tempfile.TemporaryDirectory(prefix="tool-movies-") as workspace:
        for path in sources:
            try:
                process(path, Path(workspace), optimize=optimize, in_place=in_place)
            except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
                print(f"{path}: {error}", file=sys.stderr)
                failed = True
    if failed:
        raise SystemExit(1)


def inspect(path: Path) -> None:
    movie = Movie.read(path.resolve())
    print(json.dumps(movie.info.raw, indent=2))
    if movie.delivery:
        with tempfile.TemporaryDirectory(prefix="tool-movies-") as workspace:
            hardware_decode(movie.path, Path(workspace))
        print("Delivery format: yes; required VideoToolbox hardware decode: passed")
    else:
        print("Delivery format: no")


def compare(original: Path, candidate: Path) -> None:
    source, output = Movie.read(original.resolve()), Movie.read(candidate.resolve())
    if not math.isclose(source.duration, output.duration, abs_tol=0.1):
        raise RuntimeError("cannot compare movies of different durations")
    with tempfile.TemporaryDirectory(prefix="tool-compare-") as workspace:
        model, frames, fidelity = quality.compare_samples(
            source.path, source.video, output.path, output.video, source.duration, Path(workspace),
        )
    size = source.path.stat().st_size
    result_size = output.path.stat().st_size
    print(
        f"{model.name}, {frames} sampled frames: mean={fidelity.mean:.2f}, p5={fidelity.fifth_percentile:.2f}; "
        f"video containers {size} -> {result_size} bytes ({1 - result_size / size:.1%} savings)"
    )
