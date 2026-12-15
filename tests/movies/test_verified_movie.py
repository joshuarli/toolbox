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
    sizes = {48: 90, 62: 100, 69: 85, 76: 80, 82: 120, 88: 130, 95: 100, 100: 140}
    scores = {48: (94, 92), 69: (97, 89), 76: (97, 89), 95: (98, 90)}

    def encode(parameter):
        encoded.append(parameter)
        return quality.Candidate(parameter, sizes[parameter], tmp_path / str(parameter))

    def evaluate(candidate):
        evaluations.append(candidate.quality)
        return quality.Fidelity(*scores.get(candidate.quality, (97, 93)))

    assert quality.search(encode, evaluate, workers=1) == [95, 62]
    assert encoded == list(quality.QUALITIES)
    assert evaluations == [76, 69, 48, 62, 95]


def test_size_and_frame_tail_policy():
    assert quality.accepts_size(100, 90)
    assert not quality.accepts_size(100, 91)
    assert not quality.accepts_size(100, 120)
    assert quality.within_growth_ceiling(100, 300)
    assert not quality.within_growth_ceiling(100, 301)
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

    def encode_full(movie, embedded, parameter, output, *, optimize, marker, copy_video=False):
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
    marker = video.info.format.raw["tags"][verified_movie.OPTIMIZER_TAG]
    assert verified_movie.provenance_status(marker, verified_movie.OPTIMIZE_POLICY_ID) == "current"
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
@needs_vmaf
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


def test_provenance_status(tmp_path):
    model = quality.Model("vmaf_v0.6.1")
    assert verified_movie.model_digest(model) == "builtin"
    rendered = verified_movie.provenance(verified_movie.OPTIMIZE_POLICY_ID, model, "q62-scenes8x12")
    assert verified_movie.provenance_status(rendered, verified_movie.OPTIMIZE_POLICY_ID) == "current"
    assert verified_movie.provenance_status(rendered, verified_movie.CONVERT_POLICY_ID) == "stale"
    digest_model = quality.Model("stub", tmp_path / "model.json")
    digest_model.path.write_text("{}")
    rendered = verified_movie.provenance(verified_movie.CONVERT_POLICY_ID, digest_model, "copy")
    assert verified_movie.provenance_status(rendered, verified_movie.CONVERT_POLICY_ID) == "current"
    assert len(rendered.split("digest=")[1].split()[0]) == 16
    assert verified_movie.provenance_status(verified_movie.LEGACY_OPTIMIZER_POLICY, verified_movie.OPTIMIZE_POLICY_ID) == "stale"
    assert verified_movie.provenance_status("", verified_movie.OPTIMIZE_POLICY_ID) == "absent"
    assert verified_movie.provenance_status(None, verified_movie.OPTIMIZE_POLICY_ID) == "absent"
    assert verified_movie.provenance_status("v9 policy=vmaf-95-90-savings-10", verified_movie.OPTIMIZE_POLICY_ID) == "stale"


def test_remuxable_video():
    hevc = probe.ProbeStream(codec_name="hevc", profile="Main 10", pix_fmt="yuv420p10le", codec_type="video")
    assert verified_movie.remuxable_video(hevc)
    assert not verified_movie.remuxable_video(probe.ProbeStream(
        codec_name="hevc", profile="Main 10", pix_fmt="yuv420p10le", codec_type="video", field_order="tb",
    ))
    assert not verified_movie.remuxable_video(probe.ProbeStream(
        codec_name="h264", profile="High", pix_fmt="yuv420p", codec_type="video",
    ))
    assert not verified_movie.remuxable_video(probe.ProbeStream(
        codec_name="hevc", profile="Main 10", pix_fmt="yuv420p", codec_type="video",
    ))


def test_convert_file_searches_within_growth_ceiling(tmp_path, monkeypatch):
    from types import SimpleNamespace

    source = tmp_path / "source.mkv"
    source.write_bytes(b"s" * 1000)
    video = probe.ProbeStream(
        index=0, codec_name="av1", codec_type="video", pix_fmt="yuv420p", avg_frame_rate="24/1",
    )
    movie = SimpleNamespace(
        path=source, video=video, duration=2.0,
        info=probe.ProbeInfo([video], probe.ProbeFormat(duration=2)),
    )
    monkeypatch.setattr(quality.Model, "select", lambda _video: quality.Model("stub"))

    def reel(path, stream, windows, directory, name):
        scratch = directory / f"{name}.yuv"
        scratch.touch()
        return quality.Reel(scratch, stream, (0.2,))

    def encode_candidate(_reference, directory, parameter):
        return quality.Candidate(parameter, parameter, directory / "candidate.mp4")

    encode_full = []
    output_bytes = {48: 3100, 62: 1500}

    def staged_encode(movie, embedded, chosen, output, *, optimize, marker, copy_video=False):
        encode_full.append(chosen)
        output.write_bytes(b"x" * output_bytes[chosen])

    monkeypatch.setattr(quality, "reel", reel)
    monkeypatch.setattr(quality, "encode_candidate", encode_candidate)
    monkeypatch.setattr(quality, "evaluate_candidate", lambda *_args: quality.Fidelity(100, 100))
    monkeypatch.setattr(verified_movie, "encode_full", staged_encode)
    encoded_video = probe.ProbeStream(index=0, codec_name="hevc", codec_type="video")
    monkeypatch.setattr(
        verified_movie.Movie, "read",
        lambda path: SimpleNamespace(path=path, video=encoded_video),
    )
    monkeypatch.setattr(quality, "score_reels", lambda *args: quality.Fidelity(96, 90))
    output = tmp_path / "staged.mp4"
    assert verified_movie.convert_file(movie, tmp_path, output, [], 0, 1000)
    assert encode_full == [48, 62]

    encode_full.clear()
    output_bytes[62] = 3100
    assert not verified_movie.convert_file(movie, tmp_path, output, [], 0, 1000)
    assert encode_full == [48, 62]


def test_validate_tracks_rejects_layout_change():
    source = probe.ProbeStream(
        index=1, codec_type="audio", codec_name="aac", channels=2, channel_layout="stereo",
        tags={"language": "eng"}, disposition={},
    )
    changed = probe.ProbeStream(
        index=0, codec_type="audio", codec_name="aac", channels=2, channel_layout="5.1",
        tags={"language": "eng"}, disposition={},
    )
    same = probe.ProbeStream(
        index=0, codec_type="audio", codec_name="aac", channels=2, channel_layout="stereo",
        tags={"language": "eng"}, disposition={},
    )
    unspecified = probe.ProbeStream(
        index=1, codec_type="audio", codec_name="aac", channels=2, channel_layout="",
        tags={"language": "eng"}, disposition={},
    )
    with pytest.raises(RuntimeError, match="channel layout"):
        verified_movie.validate_tracks([(source, "aac")], [changed])
    verified_movie.validate_tracks([(source, "aac")], [same])
    verified_movie.validate_tracks([(unspecified, "aac")], [same])


def test_av_offset_detects_shift(tmp_path):
    first = tmp_path / "first.mp4"
    quality.run([
        *quality.FFMPEG, "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=24",
        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "2",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", str(first),
    ])
    delayed = tmp_path / "delayed.mp4"
    quality.run([
        *quality.FFMPEG, "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=24",
        "-itsoffset", "0.5", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "2",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", str(delayed),
    ])
    first_info, delayed_info = probe.ffprobe(first), probe.ffprobe(delayed)
    base = verified_movie.av_offset(first_info, first, first_info.first_video.index)
    shifted = verified_movie.av_offset(delayed_info, delayed, delayed_info.first_video.index)
    assert base is not None
    assert shifted is not None
    assert abs(shifted - base) > 0.05
    assert abs(base) < 0.05


def test_color_metadata_scans_start_middle_end(monkeypatch):
    from types import SimpleNamespace

    video = probe.ProbeStream(
        index=0, codec_name="hevc", codec_type="video",
        color_transfer="smpte2084", avg_frame_rate="24/1",
    )
    movie = SimpleNamespace(path="movie.mp4", video=video, duration=100.0)
    calls = []

    def fake_run(command, *args, **kwargs):
        calls.append(command[command.index("-read_intervals") + 1])
        return '{"frames": []}'

    monkeypatch.setattr(quality, "run", fake_run)
    assert verified_movie.color_metadata(movie) == []
    assert len(calls) == 3
    starts = sorted(float(call.split("%")[0]) for call in calls)
    assert starts[0] == 0.0
    assert starts[1] > 40.0
    assert starts[2] > 90.0

    def dynamic_run(command, *args, **kwargs):
        return '{"frames": [{"side_data_list": [{"side_data_type": "Dolby Vision RPU"}]}]}'

    monkeypatch.setattr(quality, "run", dynamic_run)
    with pytest.raises(RuntimeError, match="dynamic HDR"):
        verified_movie.color_metadata(movie)


@needs_videotoolbox
@needs_vmaf
def test_stale_policy_kept_without_reencode(tmp_path, capsys, monkeypatch):
    source = tmp_path / "bloated.mkv"
    quality.run([
        *quality.FFMPEG, "-i", str(FIXTURE_DIR / "bloated-mpeg2.mkv"), "-map", "0", "-c", "copy", str(source),
    ])
    verified_movie.process(source, tmp_path, optimize=True, in_place=False)
    output = tmp_path / "bloated-optimized.mp4"
    quality.run([
        *quality.FFMPEG, "-i", str(output), "-c", "copy",
        "-metadata", f"{verified_movie.OPTIMIZER_TAG}={verified_movie.LEGACY_OPTIMIZER_POLICY}",
        "-movflags", "+faststart+use_metadata_tags", str(tmp_path / "stale.mp4"),
    ])
    stale = tmp_path / "stale.mp4"
    before = stale.stat().st_size

    def no_encode(*args, **kwargs):
        raise AssertionError("stale policy must not re-encode")

    monkeypatch.setattr(verified_movie, "encode_full", no_encode)
    verified_movie.process(stale, tmp_path, optimize=True, in_place=True)
    assert "prior policy" in capsys.readouterr().out
    assert stale.stat().st_size == before


@needs_videotoolbox
def test_convert_remux_copies_hevc_video(tmp_path, capsys):
    source = tmp_path / "hevc.mkv"
    quality.run([
        *quality.FFMPEG, "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24",
        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "2",
        *quality.VIDEO_ENCODER, "-q:v", "100", "-c:a", "aac", "-ac", "2", str(source),
    ])
    assert probe.ffprobe(source).first_video.codec_name == "hevc"
    verified_movie.process(source, tmp_path, optimize=False, in_place=False)
    output = tmp_path / "hevc-converted.mp4"
    assert "stream-copied" in capsys.readouterr().out
    assert verified_movie.Movie.read(output).delivery
    marker = probe.ffprobe(output).format.raw["tags"][verified_movie.OPTIMIZER_TAG]
    assert verified_movie.provenance_status(marker, verified_movie.CONVERT_POLICY_ID) == "current"
    assert "detail=copy" in marker
    hashes = [
        quality.run([*quality.FFMPEG, "-i", str(path), "-map", "0:v", "-c", "copy", "-f", "hash", "-"])
        for path in (source, output)
    ]
    assert hashes[0] == hashes[1]
