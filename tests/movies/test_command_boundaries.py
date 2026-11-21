import json
import subprocess
from pathlib import Path

import pytest

from tool import cli
from tool.movies import generate_movie_library, merge_srt, scraper

from .conftest import FIXTURE_DIR, ffmpeg_names


@pytest.fixture
def movie_db(monkeypatch, tmp_path):
    monkeypatch.setenv("MOVIES_DATA_DIR", str(tmp_path / "data"))
    db = scraper.init_db()
    db.execute(
        "INSERT INTO movie (slug, title, year, enriched_at) VALUES (?, ?, ?, ?)",
        ("quiet-volcano", "Quiet Volcano", 2001, 1),
    )
    db.commit()
    db.close()


def test_rename_dry_run_apply_and_collision(movie_db, tmp_path, capsys):
    directory = tmp_path / "films"
    directory.mkdir()
    source = directory / "Quiet.Volcano.2001.mkv"
    source.write_bytes(b"original")
    destination = directory / "Quiet Volcano (2001).mkv"
    before = sorted(p.name for p in directory.iterdir())
    assert cli.main(["movies", "rename", str(source)]) == 0
    output = capsys.readouterr().out
    assert source.name in output
    assert destination.name in output
    assert "would be renamed" in output
    assert sorted(p.name for p in directory.iterdir()) == before
    assert source.read_bytes() == b"original"

    destination.write_bytes(b"existing")
    assert cli.main(["movies", "rename", "--apply", str(source)]) == 0
    assert "destination already exists" in capsys.readouterr().out
    assert source.read_bytes() == b"original"
    assert destination.read_bytes() == b"existing"

    destination.unlink()
    assert cli.main(["movies", "rename", "--apply", str(source)]) == 0
    assert not source.exists()
    assert destination.read_bytes() == b"original"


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
