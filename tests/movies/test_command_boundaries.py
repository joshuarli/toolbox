import json
import subprocess
from pathlib import Path

import pytest

from tool import cli
from tool.movies import generate_movie_library, merge_srt, probe

from .conftest import FIXTURE_DIR, ffmpeg_names


def test_mkvtomp4_cli_defaults_to_dry_run(tmp_path):
    source = tmp_path / "movie.mkv"
    source.write_bytes((FIXTURE_DIR / "two-audio.mkv").read_bytes())
    assert cli.main(["movies", "mkvtomp4", str(source)]) == 0
    assert sorted(p.name for p in tmp_path.iterdir()) == ["movie.mkv"]


needs_video = pytest.mark.skipif(
    "lavfi" not in ffmpeg_names("-devices")
    or "mpeg4" not in ffmpeg_names("-encoders")
    or "mov_text" not in ffmpeg_names("-encoders")
    or "mp4" not in ffmpeg_names("-muxers"),
    reason="lavfi, mpeg4, mov_text and mp4 required",
)


def make_video(path: Path):
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=size=32x32:rate=1:duration=1", "-c:v", "mpeg4", str(path)],
        check=True,
        capture_output=True,
    )


@needs_video
def test_merge_srt_success_and_failure(monkeypatch, tmp_path):
    video = tmp_path / "film.mp4"
    subtitle = tmp_path / "film.srt"
    make_video(video)
    subtitle.write_text("1\n00:00:00,000 --> 00:00:00,900\nHello\n")
    trashed = []

    def trash(path):
        trashed.append(path.name)
        path.unlink()
        return True

    monkeypatch.setattr(merge_srt, "trash_file", trash)
    assert cli.main(["movies", "merge-srt", str(tmp_path)]) == 0
    streams = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "s", "-show_entries", "stream=codec_name", "-of", "json", str(video)],
        check=True, capture_output=True, text=True,
    )
    assert json.loads(streams.stdout)["streams"] == [{"codec_name": "mov_text"}]
    assert trashed == ["film.srt"]
    assert not subtitle.exists()

    original = video.read_bytes()
    subtitle.write_bytes(b"")
    with pytest.raises(SystemExit) as exc:
        cli.main(["movies", "merge-srt", str(tmp_path)])
    assert exc.value.code == 1
    assert video.read_bytes() == original
    assert subtitle.read_bytes() == b""
    assert trashed == ["film.srt"]


@needs_video
def test_merge_srt_refuses_video_avfoundation_cannot_decode(monkeypatch, tmp_path):
    video = tmp_path / "film.mp4"
    video.write_bytes(b"user video")
    subtitle = tmp_path / "film.srt"
    subtitle.write_text("1\n00:00:00,000 --> 00:00:00,900\nHello\n")
    av1 = probe.ProbeStream(index=0, codec_type="video", codec_name="av1", pix_fmt="yuv420p")
    monkeypatch.setattr(merge_srt.probe, "ffprobe", lambda _path: probe.ProbeInfo([av1], probe.ProbeFormat()))
    monkeypatch.setattr(merge_srt, "trash_file", lambda _path: pytest.fail("must not trash the subtitle"))
    with pytest.raises(SystemExit) as exc:
        cli.main(["movies", "merge-srt", str(tmp_path)])
    assert exc.value.code == 1
    assert video.read_bytes() == b"user video"
    assert subtitle.exists()


@needs_video
def test_merge_srt_leaves_colliding_tmp_name_alone(monkeypatch, tmp_path):
    video = tmp_path / "film.mp4"
    subtitle = tmp_path / "film.srt"
    make_video(video)
    subtitle.write_text("1\n00:00:00,000 --> 00:00:00,900\nHello\n")
    decoy = tmp_path / "film.merge-tmp.mp4"
    decoy.write_bytes(b"user file, not ours")
    trashed = []

    def trash(path):
        trashed.append(path.name)
        path.unlink()
        return True

    monkeypatch.setattr(merge_srt, "trash_file", trash)
    assert cli.main(["movies", "merge-srt", str(tmp_path)]) == 0
    assert decoy.read_bytes() == b"user file, not ours"
    assert trashed == ["film.srt"]
    streams = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "s", "-show_entries", "stream=codec_name", "-of", "json", str(video)],
        check=True, capture_output=True, text=True,
    )
    assert json.loads(streams.stdout)["streams"] == [{"codec_name": "mov_text"}]


@needs_video
def test_generate_library_offline(monkeypatch, tmp_path):
    films = tmp_path / "films"
    films.mkdir()
    make_video(films / "Quiet Volcano.mp4")
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("MOVIES_DATA_DIR", str(tmp_path / "data"))
    monkeypatch.setattr(generate_movie_library, "get_movie_metadata", lambda _: {"director": "Ada Example", "year": "2001"})
    assert cli.main(["movies", "generate-library", "generate", str(films)]) == 0
    html = (tmp_path / "library.html").read_text()
    assert "Quiet Volcano.mp4" in html
    assert "Ada Example" in html
    assert "2001" in html
    assert "32x32" in html
