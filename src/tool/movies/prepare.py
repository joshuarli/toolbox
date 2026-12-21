import json
import math
import os
import shutil
import signal
import subprocess
import sys
import tempfile
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

from tool.movies import merge_srt, probe
from tool.movies import movie_quality as quality
from tool.movies.encode import collect_sources
from tool.movies.publish import (
    fsync_directory,
    fsync_file,
    publish_outputs,
    source_identity,
)
from tool.movies.verified_movie import (
    Movie,
    copy_audio,
    disposition,
    encode_sidecar,
    hardware_decode,
    language,
    validate_preserved,
)

PREPARED_TAG = "toolbox_prepared"
SAMPLE_SECONDS = 2.0
PREDICTION_SLACK = 1.5
STYLED_SUBTITLES = {"ass", "ssa"}
SUBTITLE_FLAGS = {"forced", "sdh", "cc"}
PLAYABLE_PIXELS = {"h264": {"yuv420p", "yuvj420p"}, "hevc": {"yuv420p", "yuv420p10le"}}
FFMPEG_DIRECTORIES = tuple(
    Path(prefix) / "opt" / formula / "bin"
    for prefix in ("/opt/homebrew", "/usr/local") for formula in ("ffmpeg", "ffmpeg-full")
)


@dataclass(frozen=True)
class Subtitle:
    path: Path
    index: int
    language: str
    disposition: str
    styled: bool
    charset: str | None = None


@dataclass(frozen=True)
class Encoder:
    """An HEVC encoder, its settings from smallest to largest output, and the fidelity its output must reach."""

    codec: str
    settings: tuple[int, ...]
    minimum_mean: float
    minimum_fifth_percentile: float
    arguments: Callable[[probe.ProbeStream, int], list[str]]

    def accepts(self, fidelity: quality.Fidelity) -> bool:
        return fidelity.meets(self.minimum_mean, self.minimum_fifth_percentile)


def videotoolbox_arguments(video: probe.ProbeStream, setting: int) -> list[str]:
    # VideoToolbox adds Dolby Vision metadata to HLG output.
    strip = ["-bsf:v", "dovi_rpu=strip=1"] if video.color_transfer == "arib-std-b67" else []
    return [*quality.VIDEO_ENCODER, "-q:v", str(setting), *quality.color_args(video), *strip]


def x265_arguments(video: probe.ProbeStream, setting: int) -> list[str]:
    return [
        "-c:v", "libx265", "-preset", "medium", "-crf", str(setting), "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1",
        "-x265-params", "log-level=error", *quality.color_args(video),
    ]


VIDEOTOOLBOX = Encoder("hevc_videotoolbox", (46, 48, 52, 54, 56, 58, 62, 69, 76), 90, 85, videotoolbox_arguments)
X265 = Encoder("libx265", (26, 24, 22, 20, 18), 95, 90, x265_arguments)


def select_ffmpeg(encoder: Encoder) -> None:
    required = {"-filters": {"libvmaf", "showinfo", "bwdif"}, "-encoders": {encoder.codec, "aac_at", "mov_text"}}
    current = shutil.which("ffmpeg")
    for directory in ([Path(current).parent] if current is not None else []) + list(FFMPEG_DIRECTORIES):
        executable = directory / "ffmpeg"
        if not executable.is_file() or not (directory / "ffprobe").is_file():
            continue
        if all(
            names <= {fields[1] for line in quality.run([str(executable), "-hide_banner", option]).splitlines() if len(fields := line.split()) > 1}
            for option, names in required.items()
        ):
            os.environ["PATH"] = f"{directory}{os.pathsep}{os.environ.get('PATH', '')}"
            return
    raise RuntimeError(f"prepare needs FFmpeg with libvmaf, {encoder.codec} and aac_at: brew install ffmpeg")


def srt_language(video: Path, srt: Path) -> str | None:
    """Return the ISO 639-2 language of a matching SRT ("und" if unstated), or None if it belongs to another video."""
    if srt.stem == video.stem:
        return "und"
    if not srt.stem.startswith(f"{video.stem}."):
        return None
    found = "und"
    for part in srt.stem[len(video.stem) + 1:].lower().split("."):
        code = merge_srt.LANG_MAP.get(part) or merge_srt.LANG_MAP.get(part.split("-")[0])
        if code is None and part not in SUBTITLE_FLAGS:
            return None
        found = code or found
    return found


def sidecar_subtitles(video: Path) -> list[Subtitle]:
    subtitles = []
    for srt in sorted(path for path in video.parent.iterdir() if path.suffix.lower() == ".srt" and path.is_file()):
        code = srt_language(video, srt)
        if code is not None:
            flags = "default" if not subtitles else "0"
            subtitles.append(Subtitle(srt, 0, code, flags, False, merge_srt.detect_srt_encoding(srt)))
    return subtitles


def embedded_subtitles(movie: Movie, *, sidecars: bool) -> list[Subtitle]:
    subtitles = []
    for track in movie.info.subtitle_streams:
        if track.codec_name in probe.TEXT_SUB_CODECS:
            flags = [flag for flag in disposition(track).split("+") if not (sidecars and flag == "default")]
            subtitles.append(Subtitle(
                movie.path, track.index, language(track), "+".join(flags) or "0", track.codec_name in STYLED_SUBTITLES,
            ))
    return subtitles


def sidecar_tracks(movie: Movie) -> list[probe.ProbeStream]:
    tracks = [track for track in movie.info.subtitle_streams if track.codec_name not in probe.TEXT_SUB_CODECS - STYLED_SUBTITLES]
    if any(track.codec_name in STYLED_SUBTITLES for track in tracks):
        tracks += [track for track in movie.info.streams if track.codec_type == "attachment"]
    return tracks


def playable(video: probe.ProbeStream) -> bool:
    return video.pix_fmt in PLAYABLE_PIXELS.get(video.codec_name, set())


def ready(movie: Movie) -> bool:
    return (
        "mp4" in str(movie.info.format.get("format_name")).split(",")
        and playable(movie.video)
        and (movie.video.codec_name != "hevc" or movie.video.get("codec_tag_string") == "hvc1")
        and all(copy_audio(track) for track in movie.info.audio_streams)
        and all(track.codec_name == "mov_text" for track in movie.info.subtitle_streams)
    )


def packets(path: Path, index: int) -> list[tuple[float, int]]:
    rows = json.loads(quality.run([
        "ffprobe", "-v", "error", "-select_streams", str(index), "-show_entries", "packet=pts_time,size", "-of", "json", str(path),
    ]))["packets"]
    return [(float(row.get("pts_time", "nan")), int(row["size"])) for row in rows]


def mux(movie: Movie, subtitles: list[Subtitle], video_args: list[str], output: Path) -> None:
    command = [*quality.FFMPEG, "-noautorotate", "-i", str(movie.path)]
    inputs = {movie.path: 0}
    for subtitle in subtitles:
        if subtitle.path not in inputs:
            inputs[subtitle.path] = len(inputs)
            command += [*(["-sub_charenc", subtitle.charset] if subtitle.charset is not None else []), "-i", str(subtitle.path)]
    command += ["-map", f"0:{movie.video.index}", *video_args]
    for index, track in enumerate(movie.info.audio_streams):
        command += ["-map", f"0:{track.index}", f"-c:a:{index}", "copy" if copy_audio(track) else "aac_at"]
        if not copy_audio(track):
            command += [f"-b:a:{index}", probe.target_audio_bitrate(track.channels, track.bit_rate // 1000)]
        command += [f"-disposition:a:{index}", disposition(track)]
    for index, subtitle in enumerate(subtitles):
        command += [
            "-map", f"{inputs[subtitle.path]}:{subtitle.index}", f"-c:s:{index}", "mov_text",
            f"-metadata:s:s:{index}", f"language={subtitle.language}", f"-disposition:s:{index}", subtitle.disposition,
        ]
    quality.run([
        *command, "-map_metadata", "0", "-map_chapters", "0", "-metadata", f"{PREPARED_TAG}=1",
        "-video_track_timescale", "90000", "-movflags", "+faststart+use_metadata_tags", str(output),
    ])


def validate_subtitles(subtitles: list[Subtitle], output: Movie) -> None:
    tracks = output.info.subtitle_streams
    if [(track.codec_name, language(track)) for track in tracks] != [("mov_text", item.language) for item in subtitles]:
        raise RuntimeError("output subtitle tracks do not match the inputs")
    for subtitle, track in zip(subtitles, tracks, strict=True):
        expected = sorted(start for start, size in packets(subtitle.path, subtitle.index) if size > 0)
        # A mov_text packet of two bytes is an empty gap between cues.
        actual = sorted(start for start, size in packets(output.path, track.index) if size > 2)
        if not actual:
            raise RuntimeError(f"no subtitle cues from {subtitle.path.name}")
        if not subtitle.styled and (
            len(expected) != len(actual)
            or not all(abs(left - right) <= 0.01 for left, right in zip(expected, actual, strict=True))
        ):
            raise RuntimeError(f"output changed subtitle cue timing from {subtitle.path.name}")


def encode_smaller(
    movie: Movie, subtitles: list[Subtitle], encoder: Encoder, directory: Path, output: Path, limit: int,
) -> bool:
    """Encode at the smallest setting that meets the encoder's fidelity gates within limit bytes. False means none did."""
    video, cadence, name = movie.video, quality.fps(movie.video), movie.path.name
    model = quality.Model.select(video)
    search_scenes, holdout_scenes = quality.scenes(movie.duration, cadence, SAMPLE_SECONDS)
    overhead = movie.path.stat().st_size - sum(size for _, size in packets(movie.path, video.index))
    settings: list[tuple[int, int]] = []
    with tempfile.TemporaryDirectory(prefix="search-", dir=directory) as workspace:
        reference = quality.reel(movie.path, video, search_scenes, Path(workspace), "search")
        for setting in encoder.settings:
            candidate = quality.encode_candidate(reference, Path(workspace), setting, encoder.arguments(video, setting))
            predicted = overhead + int(candidate.size * movie.duration * cadence / len(reference.timestamps))
            # Sampled scenes have predicted up to 1.5 times the size of the finished file.
            if predicted > limit * PREDICTION_SLACK:
                break
            if encoder.accepts(quality.evaluate_candidate(reference, model, candidate)):
                settings.append((setting, predicted))
                if len(settings) == quality.FULL_ATTEMPTS:
                    break
    for setting, predicted in settings:
        print(f"{name}: encoding with {encoder.codec} at {setting}, about {predicted / 1e9:.2f} GB", flush=True)
        mux(movie, subtitles, [
            *encoder.arguments(video, setting), "-vf", quality.video_filter(video, "yuv420p10le"),
            "-fps_mode", "passthrough", "-enc_time_base:v", "demux",
        ], output)
        if output.stat().st_size > limit:
            return False
        with tempfile.TemporaryDirectory(prefix="holdout-", dir=directory) as workspace:
            scratch = Path(workspace)
            reference = quality.reel(movie.path, video, holdout_scenes, scratch, "reference")
            distorted = quality.reel(output, Movie.read(output).video, holdout_scenes, scratch, "distorted")
            fidelity = quality.score_reels(distorted, reference, model, scratch)
        print(f"{name}: {encoder.codec} at {setting}, {model.name} mean={fidelity.mean:.2f}, p5={fidelity.fifth_percentile:.2f}", flush=True)
        if encoder.accepts(fidelity):
            return True
    return False


def produce(movie: Movie, subtitles: list[Subtitle], encoder: Encoder, directory: Path, output: Path) -> str:
    size = movie.path.stat().st_size
    if not playable(movie.video):
        if not encode_smaller(movie, subtitles, encoder, directory, output, size * quality.CONVERT_GROWTH_CEILING):
            raise RuntimeError(f"no HEVC encode met the fidelity gates within {quality.CONVERT_GROWTH_CEILING}× the source size")
        return "encoded to HEVC"
    if movie.video.codec_name == "h264":
        try:
            if encode_smaller(movie, subtitles, encoder, directory, output, size * 9 // 10):
                return "encoded to HEVC"
        except RuntimeError as error:
            print(f"{movie.path.name}: cannot verify a smaller encode: {error}", file=sys.stderr)
    tag = ["-tag:v", "hvc1"] if movie.video.codec_name == "hevc" else []
    mux(movie, subtitles, ["-c:v", "copy", *tag], output)
    return "video copied unchanged"


def prepare(path: Path, encoder: Encoder, helper_directory: Path) -> None:
    path = path.resolve()
    movie = Movie.read(path)
    if PREPARED_TAG in movie.info.format.raw.get("tags", {}):
        print(f"{path.name}: already prepared")
        return
    sidecars = sidecar_subtitles(path)
    if ready(movie) and not sidecars:
        hardware_decode(path, helper_directory)
        print(f"{path.name}: already Apple-ready")
        return
    destination = path.with_name(f"{path.stem}-prepared.mp4" if path.suffix.lower() == ".mp4" else f"{path.stem}.mp4")
    if os.path.lexists(destination):
        print(f"{path.name}: skipped, {destination.name} exists")
        return
    if quality.fps(movie.video) <= 0 or not math.isfinite(movie.duration) or movie.duration <= 0:
        raise RuntimeError("source needs a known cadence and duration")
    kept = {movie.video.index} | {
        track.index for track in [*movie.info.audio_streams, *movie.info.subtitle_streams, *sidecar_tracks(movie)]
    }
    for track in movie.info.streams:
        if track.index not in kept and not movie.is_chapter_track(track):
            print(f"{path.name}: leaving out track {track.index} ({track.codec_type}/{track.codec_name})")
    subtitles = [*sidecars, *embedded_subtitles(movie, sidecars=bool(sidecars))]
    identities = {source: source_identity(source) for source in [path, *(item.path for item in sidecars)]}
    print(f"{path.name}: preparing" + "".join(f" + {item.path.name}" for item in sidecars), flush=True)
    with tempfile.TemporaryDirectory(prefix=".movie-", dir=path.parent) as workspace:
        directory = Path(workspace)
        staged = directory / destination.name
        outcome = produce(movie, subtitles, encoder, directory, staged)
        output = Movie.read(staged)
        if not ready(output):
            raise RuntimeError("output is not an Apple-ready MP4")
        validate_subtitles(subtitles, output)
        validate_preserved(movie, output, helper_directory)
        artifacts = [(staged, destination)]
        if external := sidecar_tracks(movie):
            sidecar = staged.with_suffix(".mks")
            encode_sidecar(movie, external, sidecar)
            artifacts.insert(0, (sidecar, destination.with_suffix(".mks")))
        if any(source_identity(source) != identity for source, identity in identities.items()):
            raise RuntimeError("source changed before publication")
        for artifact, _ in artifacts:
            fsync_file(artifact)
        publish_outputs(artifacts)
        fsync_directory(path.parent)
    before, after = identities[path][3], destination.stat().st_size
    print(f"{path.name}: wrote {destination.name}, {outcome}, {before / 1e9:.2f} → {after / 1e9:.2f} GB", flush=True)


def prepare_paths(paths: list[Path], encoder: Encoder = VIDEOTOOLBOX) -> None:
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    select_ffmpeg(encoder)
    sources = collect_sources(paths)
    if not sources:
        raise RuntimeError("no movies found")
    failed = False
    with tempfile.TemporaryDirectory(prefix="tool-movies-") as workspace:
        for path in sources:
            try:
                prepare(path, encoder, Path(workspace))
            except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
                print(f"{path.name}: {error}", file=sys.stderr)
                failed = True
    if failed:
        raise SystemExit(1)
