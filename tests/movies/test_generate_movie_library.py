import hashlib
import os
from unittest.mock import MagicMock

import pytest

from tool import cli
from tool.movies import generate_movie_library


class _Response:
    def __init__(self, payload: bytes):
        self._payload = payload

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def read(self):
        return self._payload


@pytest.fixture
def isolated_library(monkeypatch, tmp_path):
    monkeypatch.setenv("MOVIES_DATA_DIR", str(tmp_path / "data"))
    monkeypatch.delenv("TMDB_API_KEY", raising=False)
    monkeypatch.setattr(generate_movie_library.shutil, "which", lambda _: None)


def test_ensure_tmdb_key_from_environment(monkeypatch):
    monkeypatch.setenv("TMDB_API_KEY", "env-key")
    monkeypatch.setattr(generate_movie_library.shutil, "which", lambda _: pytest.fail("vault must not be consulted"))
    assert generate_movie_library.ensure_tmdb_key() is True


def test_ensure_tmdb_key_from_vault(monkeypatch):
    monkeypatch.delenv("TMDB_API_KEY", raising=False)
    monkeypatch.setattr(generate_movie_library.shutil, "which", lambda name: "/usr/local/bin/vault" if name == "vault" else None)
    run = MagicMock(return_value=MagicMock(returncode=0, stdout="vault-key\n"))
    monkeypatch.setattr(generate_movie_library.subprocess, "run", run)
    assert generate_movie_library.ensure_tmdb_key() is True
    assert os.environ["TMDB_API_KEY"] == "vault-key"
    assert run.call_args.args[0] == ["vault", "get", "TMDB_API_KEY"]


def test_ensure_tmdb_key_unavailable(isolated_library):
    assert generate_movie_library.ensure_tmdb_key() is False
    assert "TMDB_API_KEY" not in os.environ


def test_fetch_without_key_exits_with_setup_hint(isolated_library, capsys):
    with pytest.raises(SystemExit) as exc:
        cli.main(["movies", "generate-library", "fetch", "Quiet Volcano"])
    assert exc.value.code == 1
    assert "TMDB_API_KEY" in capsys.readouterr().err


def test_fetch_uses_key_from_environment(isolated_library, monkeypatch):
    monkeypatch.setenv("TMDB_API_KEY", "unit-test-key")
    urls = []

    def fake_urlopen(url):
        urls.append(url)
        if "/search/movie?" in url:
            return _Response(b'{"results": [{"id": 42}]}')
        if "/movie/42?" in url:
            payload = (
                b'{"title": "Quiet Volcano", "release_date": "2001-05-06", '
                b'"credits": {"crew": [{"job": "Director", "name": "Ada Example"}]}}'
            )
            return _Response(payload)
        raise AssertionError(f"unexpected URL: {url}")

    monkeypatch.setattr(generate_movie_library.urllib.request, "urlopen", fake_urlopen)
    meta = generate_movie_library.get_movie_metadata("Quiet Volcano.mkv")
    assert meta["director"] == "Ada Example"
    assert meta["year"] == "2001"
    assert len(urls) == 2
    assert all("api_key=unit-test-key" in url for url in urls)


def test_cached_metadata_needs_no_key(isolated_library, tmp_path):
    cached = tmp_path / "data" / "movie-library-data"
    cached.mkdir(parents=True)
    digest = hashlib.md5(b"Quiet Volcano").hexdigest()
    (cached / f"{digest}.json").write_text('{"director": "Ada Example", "year": "2001"}')
    assert generate_movie_library.get_movie_metadata("Quiet Volcano.mkv") == {
        "director": "Ada Example",
        "year": "2001",
    }
