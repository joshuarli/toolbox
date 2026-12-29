import hashlib
import json
import subprocess
from pathlib import Path

import pytest

from tool import cli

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
def test_generate_library_offline(monkeypatch, tmp_path):
    films = tmp_path / "films"
    films.mkdir()
    make_video(films / "Quiet Volcano.mp4")
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("MOVIES_DATA_DIR", str(tmp_path / "data"))
    cache_dir = tmp_path / "data" / "movie-library-data"
    cache_dir.mkdir(parents=True)
    digest = hashlib.md5(b"Quiet Volcano").hexdigest()
    (cache_dir / f"{digest}.json").write_text(json.dumps({"director": "Ada Example", "year": "2001"}))
    assert cli.main(["movies", "generate-library", "generate", str(films)]) == 0
    html = (tmp_path / "library.html").read_text()
    assert "Quiet Volcano.mp4" in html
    assert "Ada Example" in html
    assert "2001" in html
    assert "32x32" in html
