import os
import subprocess
import sys
from pathlib import Path


def _fetch_without_key(root, env):
    return subprocess.run(
        [sys.executable, "-m", "tool", "movies", "generate-library", "fetch", "Quiet Volcano"],
        cwd=root,
        capture_output=True,
        text=True,
        timeout=60,
        env=env,
    )


def test_data_dir_resolution_via_fetch_no_key(tmp_path):
    root = Path(__file__).resolve().parents[2]
    env = dict(os.environ)
    env.pop("TMDB_API_KEY", None)
    env["PATH"] = "/nonexistent"

    override = tmp_path / "data"
    env["MOVIES_DATA_DIR"] = str(override)
    result = _fetch_without_key(root, env)
    assert result.returncode == 1
    assert "TMDB_API_KEY" in result.stderr
    assert (override / "movie-library-data").is_dir()

    env.pop("MOVIES_DATA_DIR", None)
    xdg = tmp_path / "xdg"
    env["XDG_DATA_HOME"] = str(xdg)
    result = _fetch_without_key(root, env)
    assert result.returncode == 1
    assert (xdg / "tool" / "movies" / "movie-library-data").is_dir()


def test_cli_help_registers_expected_subcommands():
    root = Path(__file__).resolve().parents[1]
    result = subprocess.run(
        [sys.executable, "-m", "tool", "movies", "--help"],
        cwd=root,
        capture_output=True,
        text=True,
        timeout=30,
    )

    assert result.returncode == 0
    for command in (
        "prepare",
        "optimize",
        "convert",
        "inspect",
        "compare",
        "encode",
        "scan",
        "generate-library",
    ):
        assert command in result.stdout

    merge_page = subprocess.run(
        [sys.executable, "-m", "tool", "movies", "merge-srt", "--help"],
        cwd=root,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert merge_page.returncode == 0
    assert merge_page.stdout.startswith("usage: tool movies merge-srt")

    mkv_page = subprocess.run(
        [sys.executable, "-m", "tool", "movies", "mkvtomp4", "--help"],
        cwd=root,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert mkv_page.returncode == 0
    assert mkv_page.stdout.startswith("usage: tool movies mkvtomp4")

    loudnorm_page = subprocess.run(
        [sys.executable, "-m", "tool", "movies", "loudnorm", "--help"],
        cwd=root,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert loudnorm_page.returncode == 0
    assert loudnorm_page.stdout.startswith("usage: tool movies loudnorm")


def test_no_module_level_cli_duplicates():
    movies = Path(__file__).resolve().parents[2] / "src" / "tool" / "movies"
    offenders = sorted(p.name for p in movies.glob("*.py") if "__main__" in p.read_text())
    assert offenders == []


def test_encode_help_describes_destination_local_staging():
    root = Path(__file__).resolve().parents[1]
    result = subprocess.run(
        [sys.executable, "-m", "tool", "movies", "encode", "--help"],
        cwd=root,
        capture_output=True,
        text=True,
        timeout=30,
    )

    assert result.returncode == 0
    assert "beside the destination" in result.stdout
