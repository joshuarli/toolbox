import os
import shutil
import signal
import subprocess
import sys
import time

import pytest

from tool import cli
from tool.movies import movie_quality as quality
from tool.movies import prepare, probe
from tool.movies.verified_movie import Movie, validate_preserved

needs_apple = pytest.mark.skipif(
    sys.platform != "darwin" or shutil.which("swiftc") is None, reason="macOS and the Swift compiler are required",
)
SRT = "1\n00:00:00,500 --> 00:00:01,000\nOlá\n\n2\n00:00:01,500 --> 00:00:02,500\nTwo\nlines\n"


@pytest.fixture
def capable_ffmpeg(monkeypatch):
    monkeypatch.setenv("PATH", os.environ["PATH"])
    try:
        prepare.select_ffmpeg(prepare.VIDEOTOOLBOX)
        prepare.select_ffmpeg(prepare.X265)
    except RuntimeError as error:
        pytest.skip(str(error))


def make_movie(path, crf, *, codec="libx264"):
    quality.run([
        *quality.FFMPEG, "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24", "-f", "lavfi", "-i", "sine=frequency=440",
        "-t", "4", "-c:v", codec, "-crf", str(crf), "-pix_fmt", "yuv420p", "-c:a", "aac", str(path),
    ])


@pytest.mark.parametrize(("name", "language"), [
    ("Film.2014.srt", "und"),
    ("Film.2014.en.srt", "eng"),
    ("Film.2014.pt-BR.forced.srt", "por"),
    ("Film.2014.2015.srt", None),
    ("Film.srt", None),
])
def test_srt_belongs_to_video_with_same_name_or_language_suffix(tmp_path, name, language):
    assert prepare.srt_language(tmp_path / "Film.2014.mkv", tmp_path / name) == language


@needs_apple
@pytest.mark.parametrize(("options", "codec"), [([], "hevc_videotoolbox"), (["--ffmpeg-only"], "libx265")])
def test_directory_merges_srt_and_shrinks_bloated_video_once(tmp_path, capable_ffmpeg, capsys, options, codec):
    source = tmp_path / "film (1080p).mkv"
    make_movie(source, 4)
    srt = source.with_suffix(".srt")
    srt.write_text(SRT)

    cli.main(["movies", "prepare", *options, str(tmp_path)])

    assert f"encoding with {codec}" in capsys.readouterr().out
    output = Movie.read(source.with_suffix(".mp4"))
    assert output.video.codec_name == "hevc"
    assert prepare.ready(output)
    assert output.path.stat().st_size <= source.stat().st_size * 0.9
    assert [track.codec_name for track in output.info.subtitle_streams] == ["mov_text"]
    text = quality.run([*quality.FFMPEG, "-i", str(output.path), "-map", "0:s:0", "-f", "srt", "-"])
    assert text.strip() == SRT.strip()
    assert srt.read_text() == SRT

    before = sorted(tmp_path.iterdir())
    prepare.prepare_paths([tmp_path])
    assert sorted(tmp_path.iterdir()) == before
    assert "already prepared" in capsys.readouterr().out


@needs_apple
def test_tight_h264_is_copied_with_its_subtitles(tmp_path, capable_ffmpeg):
    source = tmp_path / "film.mkv"
    make_movie(source, 40)
    source.with_suffix(".en.srt").write_text(SRT)

    prepare.prepare_paths([source])

    output = Movie.read(tmp_path / "film.mp4")
    assert output.video.codec_name == "h264"
    assert [probe_language(track) for track in output.info.subtitle_streams] == ["eng"]
    assert [size for _, size in prepare.packets(output.path, output.video.index)] == [
        size for _, size in prepare.packets(source, Movie.read(source).video.index)
    ]


def probe_language(track: probe.ProbeStream) -> str:
    return track.tags["language"]


@needs_apple
def test_srt_without_cues_publishes_nothing(tmp_path, capable_ffmpeg, capsys):
    source = tmp_path / "film.mkv"
    make_movie(source, 40)
    source.with_suffix(".srt").write_text("not a subtitle\n")

    with pytest.raises(SystemExit):
        prepare.prepare_paths([tmp_path])

    assert sorted(path.name for path in tmp_path.iterdir()) == ["film.mkv", "film.srt"]
    assert "film.mkv:" in capsys.readouterr().err


def test_missing_subtitle_timestamp_is_rejected(tmp_path, monkeypatch):
    track = probe.ProbeStream(index=2, codec_type="subtitle", codec_name="mov_text")
    video = probe.ProbeStream(index=0, codec_type="video", codec_name="h264")
    output = Movie(tmp_path / "out.mp4", probe.ProbeInfo([video, track], probe.ProbeFormat(duration=2)), video)
    subtitle = prepare.Subtitle(tmp_path / "in.srt", 0, "und", "default", False)
    monkeypatch.setattr(prepare, "packets", lambda path, _index: [(1.0 if path == subtitle.path else float("nan"), 10)])

    with pytest.raises(RuntimeError, match="cue timing"):
        prepare.validate_subtitles([subtitle], output)


def test_lost_full_range_tag_is_rejected(tmp_path):
    def movie(**color):
        video = probe.ProbeStream(index=0, codec_type="video", codec_name="h264", avg_frame_rate="24/1", **color)
        return Movie(tmp_path / "film.mp4", probe.ProbeInfo([video], probe.ProbeFormat(duration=2)), video)

    with pytest.raises(RuntimeError, match="color"):
        validate_preserved(movie(color_range="pc"), movie(), tmp_path)


@needs_apple
@pytest.mark.parametrize("stop", [signal.SIGINT, signal.SIGTERM])
def test_interrupt_leaves_only_the_source(tmp_path, capable_ffmpeg, stop):
    source = tmp_path / "film.mkv"
    make_movie(source, 4)
    process = subprocess.Popen(
        [sys.executable, "-m", "tool", "movies", "prepare", str(tmp_path)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    deadline = time.monotonic() + 30
    while not list(tmp_path.glob(".movie-*")) and time.monotonic() < deadline:
        time.sleep(0.01)
    process.send_signal(stop)
    process.communicate(timeout=30)

    assert process.returncode == 130
    assert list(tmp_path.iterdir()) == [source]
