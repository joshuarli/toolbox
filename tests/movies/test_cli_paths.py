import subprocess
import sys
from pathlib import Path

from tool.movies import paths


def test_paths_use_env_override(monkeypatch, tmp_path):
    data = tmp_path / "data"
    monkeypatch.setenv("MOVIES_DATA_DIR", str(data))

    assert paths.data_dir() == data
    assert paths.db_path() == data / "letterboxd.db"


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
        "optimize",
        "convert",
        "inspect",
        "compare",
        "encode",
        "loudnorm",
        "scan",
        "search",
        "rename",
        "scrape",
        "seed",
        "login",
        "kill",
        "generate-library",
    ):
        assert command in result.stdout


def test_serve_binds_loopback_unless_host_is_given():
    from tool.movies.cli import build_parser

    parser = build_parser()
    assert parser.parse_args(["serve"]).host == "127.0.0.1"
    assert parser.parse_args(["serve", "--host", "0.0.0.0"]).host == "0.0.0.0"
