import subprocess
import sys
from pathlib import Path

from tool.movies import paths


def test_paths_use_env_override(monkeypatch, tmp_path):
    data = tmp_path / "data"
    monkeypatch.setenv("MOVIES_DATA_DIR", str(data))

    assert paths.data_dir() == data


def test_paths_default_is_checkout_independent(monkeypatch, tmp_path):
    monkeypatch.delenv("MOVIES_DATA_DIR", raising=False)
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path))

    assert paths.data_dir() == tmp_path / "tool" / "movies"
    assert Path(__file__).resolve().parents[2] not in paths.data_dir().parents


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
