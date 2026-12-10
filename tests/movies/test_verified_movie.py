import shutil
import sys
from itertools import pairwise
from pathlib import Path

import pytest

from tool.movies import movie_quality as quality
from tool.movies import probe, verified_movie

from .conftest import FIXTURE_DIR, ffmpeg_names

needs_videotoolbox = pytest.mark.skipif(
    sys.platform != "darwin" or shutil.which("swiftc") is None
    or not {"hevc_videotoolbox", "aac_at"} <= ffmpeg_names("-encoders"),
    reason="VideoToolbox, AudioToolbox and the Swift compiler are required",
)
needs_vmaf = pytest.mark.skipif("libvmaf" not in ffmpeg_names("-filters"), reason="libvmaf filter not available")


def test_search_uses_measured_fidelity_and_size():
    evaluations = []

    def evaluate(parameter):
        evaluations.append(parameter)
        sizes = {48: 90, 62: 120, 76: 80, 88: 130, 95: 100, 100: 140}
        scores = {48: (94, 92), 76: (97, 89), 95: (95, 90)}
        return quality.Candidate(parameter, sizes[parameter], quality.Fidelity(*scores.get(parameter, (97, 93))))

    assert [candidate.quality for candidate in quality.search(evaluate)] == [95, 62, 88, 100]
    assert evaluations == list(quality.QUALITIES)


def test_size_and_frame_tail_policy():
    assert quality.accepts_size(100, 90)
    assert not quality.accepts_size(100, 91)
    assert not quality.accepts_size(100, 120)
    scores = quality.Fidelity.from_frames([89] * 5 + [100] * 95)
    assert scores.mean > 95
    assert scores.fifth_percentile == 89
    assert not scores.qualifies


def test_scene_windows_keep_validation_separate():
    search, holdout = quality.scenes(7200, 24)
    assert len(search) == len(holdout) == 8
    assert 0 < search[0].start < 600
    assert 6600 < holdout[-1].start < 7200
    windows = sorted(search + holdout, key=lambda window: window.start)
    assert all(left.start + left.frames / 24 < right.start for left, right in pairwise(windows))


def test_model_uses_newest_4k_hdr_hfr_variant(tmp_path):
    def install(name):
        folder = tmp_path / name
        folder.mkdir()
        model = folder / f"{name}_1d5h_2160.json"
        model.touch()
        return model

    install("vmaf_v1.0.16_hfr")
    install("hdr_vmaf_v1.1.8_hfr")
    expected = install("hdr_vmaf_v1.1.12_hfr")
    video = probe.ProbeStream(width=3840, height=2160, avg_frame_rate="60/1", color_transfer="smpte2084")
    model = quality.Model.select(video, (tmp_path,))
    assert model.hdr
    assert model.path == expected


@pytest.mark.parametrize(("first_size", "first_p5"), [(91, 97), (80, 89)])
def test_actual_final_bytes_and_holdout_gate_in_place(tmp_path, monkeypatch, first_size, first_p5):
    original = tmp_path / "source.mp4"
    original.write_bytes(b"s" * 100)
    video = probe.ProbeStream(index=0, codec_name="av1", codec_type="video", pix_fmt="yuv420p", avg_frame_rate="24/1")
    source = verified_movie.Movie(original, probe.ProbeInfo([video], probe.ProbeFormat(duration=2)), video)
    monkeypatch.setattr(verified_movie.Movie, "read", lambda path: source)
    evaluated = []
    encoded = []
    holdout = []
    structural = []
    monkeypatch.setattr(quality.Model, "select", lambda _video: quality.Model("stub"))

    def reel(path, stream, windows, directory, name):
        scratch = directory / name
        scratch.touch()
        if name == "actual":
            holdout.append((windows, path.read_bytes()))
        return quality.Reel(scratch, stream, (0.2,))

    def score(_distorted, _reference, _model, _directory):
        tail = first_p5 if len(encoded) == 1 else 90
        return quality.Fidelity(96, tail)

    def evaluate(reference, model, directory, parameter):
        evaluated.append(parameter)
        return quality.Candidate(parameter, parameter, quality.Fidelity(100, 100))

    def encode_full(movie, embedded, parameter, output, *, optimize):
        encoded.append(parameter)
        output.write_bytes(b"x" * first_size if len(encoded) == 1 else b"y" * 90)

    monkeypatch.setattr(quality, "reel", reel)
    monkeypatch.setattr(quality, "evaluate_candidate", evaluate)
    monkeypatch.setattr(quality, "score_reels", score)
    monkeypatch.setattr(verified_movie, "encode_full", encode_full)
    monkeypatch.setattr(verified_movie, "validate", lambda *args: structural.append(args))
    verified_movie.process(original, tmp_path, optimize=True, in_place=True)

    _, held_scenes = quality.scenes(2, 24)
    assert evaluated == list(quality.QUALITIES)
    assert encoded == list(quality.QUALITIES[:2])
    assert holdout[-1] == (held_scenes, b"y" * 90)
    assert len(holdout) == (1 if first_size > 90 else 2)
    assert len(structural) == 1
    assert original.read_bytes() == b"y" * 90


@needs_videotoolbox
@needs_vmaf
def test_optimize_actual_video_in_place_is_idempotent(tmp_path, capsys):
    source = tmp_path / "bloated.mp4"
    quality.run([
        *quality.FFMPEG, "-i", str(FIXTURE_DIR / "bloated-mpeg2.mkv"), "-map", "0", "-c", "copy", str(source),
    ])
    original_size = source.stat().st_size
    verified_movie.process(source, tmp_path, optimize=True, in_place=True)
    video = verified_movie.Movie.read(source)
    assert video.delivery
    assert video.info.format.raw["tags"][verified_movie.OPTIMIZER_TAG] == verified_movie.OPTIMIZER_POLICY
    assert quality.accepts_size(original_size, source.stat().st_size)
    assert "holdout mean=" in capsys.readouterr().out

    identity = verified_movie.source_identity(source)
    verified_movie.process(source, tmp_path, optimize=True, in_place=True)
    assert "already optimized" in capsys.readouterr().out
    assert verified_movie.source_identity(source) == identity


@needs_videotoolbox
def test_convert_preserves_audio_and_lossless_subtitle_sidecar(tmp_path: Path):
    source = tmp_path / "french.mkv"
    shutil.copy2(FIXTURE_DIR / "french-sub-two-audio.mkv", source)
    verified_movie.process(source, tmp_path, optimize=False, in_place=False)
    output = verified_movie.Movie.read(tmp_path / "french-converted.mp4")
    assert output.delivery
    assert [(track.codec_name, track.tags["language"]) for track in output.info.audio_streams] == [
        ("aac", "eng"), ("aac", "jpn"),
    ]
    original = probe.ffprobe(source)
    subtitle = probe.ffprobe(tmp_path / "french-converted.mks").subtitle_streams
    assert [(track.codec_name, track.tags["language"]) for track in subtitle] == [("subrip", "fra")]
    streams = [f"0:{original.subtitle_streams[0].index}", f"0:{subtitle[0].index}"]
    paths = [source, tmp_path / "french-converted.mks"]
    hashes = [
        quality.run([*quality.FFMPEG, "-i", str(path), "-map", stream, "-c", "copy", "-f", "hash", "-"])
        for path, stream in zip(paths, streams, strict=True)
    ]
    assert hashes[0] == hashes[1]
