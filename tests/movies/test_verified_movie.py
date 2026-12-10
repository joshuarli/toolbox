import shutil
import subprocess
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


def test_search_uses_measured_fidelity_and_size(tmp_path):
    encoded = []
    evaluations = []
    sizes = {48: 90, 62: 100, 76: 80, 88: 130, 95: 100, 100: 140}
    scores = {48: (94, 92), 76: (97, 89), 95: (98, 90)}

    def encode(parameter):
        encoded.append(parameter)
        return quality.Candidate(parameter, sizes[parameter], tmp_path / str(parameter))

    def evaluate(candidate):
        evaluations.append(candidate.quality)
        return quality.Fidelity(*scores.get(candidate.quality, (97, 93)))

    assert quality.search(encode, evaluate, workers=1) == [95, 62]
    assert encoded == list(quality.QUALITIES)
    assert evaluations == [76, 48, 62, 95]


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

    def encode_candidate(reference, directory, parameter):
        evaluated.append(parameter)
        return quality.Candidate(parameter, parameter, directory / str(parameter))

    def encode_full(movie, embedded, parameter, output, *, optimize):
        encoded.append(parameter)
        output.write_bytes(b"x" * first_size if len(encoded) == 1 else b"y" * 90)

    monkeypatch.setattr(quality, "reel", reel)
    monkeypatch.setattr(quality, "encode_candidate", encode_candidate)
    monkeypatch.setattr(quality, "evaluate_candidate", lambda *_args: quality.Fidelity(100, 100))
    monkeypatch.setattr(quality, "score_reels", score)
    monkeypatch.setattr(verified_movie, "encode_full", encode_full)
    monkeypatch.setattr(verified_movie, "validate", lambda *args: structural.append(args))
    verified_movie.process(original, tmp_path, optimize=True, in_place=True)

    _, held_scenes = quality.scenes(2, 24)
    assert sorted(evaluated) == list(quality.QUALITIES)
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
@pytest.mark.parametrize("transfer", ["smpte2084", "arib-std-b67"])
def test_optimize_actual_hdr_preserves_transfer_and_passes_holdout(tmp_path, capsys, transfer):
    if shutil.which("vmaf") is None:
        pytest.skip("standalone HDR VMAF executable not available")
    usage = subprocess.run(["vmaf"], capture_output=True, text=True, check=False, timeout=10)
    if "--color_trc_ref" not in usage.stderr + usage.stdout:
        pytest.skip("standalone VMAF does not support HDR color arguments")
    if transfer == "arib-std-b67" and "zscale" not in ffmpeg_names("-filters"):
        pytest.skip("HLG scoring requires the zscale filter")
    try:
        model = quality.Model.select(probe.ProbeStream(width=640, height=360, color_transfer=transfer))
    except RuntimeError as error:
        pytest.skip(str(error))

    source = tmp_path / "hdr.mp4"
    color = f"range=limited:color_primaries=bt2020:color_trc={transfer}:colorspace=bt2020nc"
    quality.run([
        *quality.FFMPEG, "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24", "-t", "8",
        "-vf", f"format=p010le,setparams={color}", *quality.VIDEO_ENCODER, "-q:v", "100",
        "-colorspace", "bt2020nc", "-color_trc", transfer, "-color_primaries", "bt2020",
        "-color_range", "tv", *(["-bsf:v", "dovi_rpu=strip=1"] if transfer == "arib-std-b67" else []), str(source),
    ])
    original = verified_movie.Movie.read(source)
    assert original.video.color_transfer == transfer
    verified_movie.process(source, tmp_path, optimize=True, in_place=False)
    output = verified_movie.Movie.read(tmp_path / "hdr-optimized.mp4")
    assert output.delivery
    assert quality.color_tags(output.video) == quality.color_tags(original.video)
    assert quality.accepts_size(source.stat().st_size, output.path.stat().st_size)
    assert f"{model.name} holdout mean=" in capsys.readouterr().out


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
