import json
import sqlite3
import threading
import urllib.request
import zlib
from http.server import HTTPServer

from tool.movies import serve
from tool.movies.serve import Handler


def _blob(obj) -> bytes:
    c = zlib.compressobj(wbits=-15)
    return c.compress(json.dumps(obj).encode()) + c.flush()


def _make_db(path) -> None:
    db = sqlite3.connect(path)
    db.execute(
        """CREATE TABLE movie (slug TEXT PRIMARY KEY, title TEXT, alt_title TEXT, year TEXT,
        directors BLOB, cast BLOB, synopsis BLOB, rating REAL, rating_count INTEGER,
        rating_dist BLOB, fans INTEGER, watched_by INTEGER, liked_by INTEGER,
        imdb_id TEXT, tmdb_id TEXT, studios BLOB, crew BLOB, backdrop_url TEXT,
        poster_url TEXT, enriched_at INTEGER, backdrop_local TEXT, poster_local TEXT)"""
    )
    db.execute(
        "INSERT INTO movie VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (
            "disorder-2015",
            "Disorder",
            "Maryland",
            "2015",
            _blob(["alice-winocour-1"]),
            _blob(["matthias-schoenaerts-1"]),
            _blob(["A bodyguard."]),
            3.2,
            4214,
            _blob([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
            100,
            5000,
            200,
            "tt1234567",
            "12345",
            _blob([]),
            _blob([{"slug": "alice-winocour-1", "role": "Writer"}]),
            "https://example.com/backdrop.jpg",
            "https://example.com/poster.jpg",
            1,
            None,
            None,
        ),
    )
    db.execute(
        "INSERT INTO movie (slug, title, enriched_at, liked_by) VALUES (?,?,?,?)",
        ("unscraped-2020", "Unscraped", None, 5),
    )
    db.commit()
    db.close()


def _live_server(tmp_path):
    db_path = tmp_path / "letterboxd.db"
    img_dir = tmp_path / "static" / "img"
    img_dir.mkdir(parents=True)
    _make_db(db_path)
    serve.configure(db_path, img_dir)
    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, f"http://127.0.0.1:{server.server_address[1]}"


def _get(base, path):
    with urllib.request.urlopen(base + path) as resp:
        return resp.status, resp.read()


def test_index_counts_only_enriched(tmp_path):
    server, base = _live_server(tmp_path)
    try:
        status, body = _get(base, "/")
        assert status == 200
        assert "1 films" in body.decode()
    finally:
        server.shutdown()
        server.server_close()


def test_api_movies_and_film_page(tmp_path):
    server, base = _live_server(tmp_path)
    try:
        status, body = _get(base, "/api/movies?offset=0")
        assert status == 200
        cards = json.loads(body)
        assert [c["id"] for c in cards] == ["disorder-2015"]

        status, body = _get(base, "/disorder-2015/")
        assert status == 200
        html = body.decode()
        assert "Disorder" in html
        assert "Alice Winocour" in html
    finally:
        server.shutdown()
        server.server_close()


def test_api_search_and_person(tmp_path):
    server, base = _live_server(tmp_path)
    try:
        status, body = _get(base, "/api/search?q=disorder")
        assert status == 200
        assert [c["id"] for c in json.loads(body)] == ["disorder-2015"]

        status, body = _get(base, "/api/person?q=alice-winocour-1")
        assert status == 200
        cards = json.loads(body)
        assert len(cards) == 1
        assert cards[0]["roles"] == ["Director", "Writer"]
    finally:
        server.shutdown()
        server.server_close()


def _insert_movie(
    db_path: str,
    slug: str,
    title: str,
    *,
    liked_by: int,
    directors: list[str] | None = None,
    enriched_at: int = 1,
) -> None:
    db = sqlite3.connect(db_path)
    db.execute(
        """INSERT INTO movie (slug, title, alt_title, year, directors, cast, synopsis, rating,
            rating_count, rating_dist, fans, watched_by, liked_by, imdb_id, tmdb_id, studios,
            crew, backdrop_url, poster_url, enriched_at, backdrop_local, poster_local)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
        (
            slug,
            title,
            None,
            "1980",
            _blob(directors or []),
            _blob([]),
            _blob([]),
            3.0,
            10,
            _blob([]),
            1,
            10,
            liked_by,
            "tt0000001",
            "1",
            _blob([]),
            _blob([]),
            None,
            None,
            enriched_at,
            None,
            None,
        ),
    )
    db.commit()
    db.close()


def test_web_and_cli_share_one_index_with_popularity_at_query_time(tmp_path, monkeypatch):
    db_path = tmp_path / "letterboxd.db"
    img_dir = tmp_path / "static" / "img"
    img_dir.mkdir(parents=True)
    _make_db(db_path)
    _insert_movie(db_path, "quiet-volcano-2016", "Quiet Volcano", liked_by=10, directors=["maria-h"])
    serve.configure(db_path, img_dir)
    import tool.movies.search as movie_search

    monkeypatch.setattr(movie_search, "db_path", lambda: db_path)

    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    base = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        status, body = _get(base, "/api/search?q=quiet")
        assert status == 200
        assert json.loads(body) == []

        assert [row["slug"] for row in movie_search.search("Quiet Volcano")] == ["quiet-volcano-2016"]
    finally:
        server.shutdown()
        server.server_close()


def test_web_search_reflects_same_count_edit_without_restart(tmp_path):
    db_path = tmp_path / "letterboxd.db"
    img_dir = tmp_path / "static" / "img"
    img_dir.mkdir(parents=True)
    _make_db(db_path)
    serve.configure(db_path, img_dir)

    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    base = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        _status, body = _get(base, "/api/search?q=disorder")
        assert [c["id"] for c in json.loads(body)] == ["disorder-2015"]

        db = sqlite3.connect(db_path)
        db.execute("UPDATE movie SET title = ? WHERE slug = ?", ("Brand New Title", "disorder-2015"))
        db.commit()
        db.close()

        _status, body = _get(base, "/api/search?q=disorder")
        assert json.loads(body) == []

        _status, body = _get(base, "/api/search?q=brand")
        assert [c["id"] for c in json.loads(body)] == ["disorder-2015"]
    finally:
        server.shutdown()
        server.server_close()


HOSTILE = '<img src=x onerror=alert(1)>'


def test_hostile_record_fields_never_reach_html_sinks(tmp_path):
    db_path = tmp_path / "letterboxd.db"
    img_dir = tmp_path / "static" / "img"
    img_dir.mkdir(parents=True)
    _make_db(db_path)
    _insert_movie(
        db_path,
        "evil-film-1999",
        HOSTILE,
        liked_by=150,
        directors=[f"evil-director{HOSTILE}"],
    )
    serve.configure(db_path, img_dir)

    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    base = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        _status, body = _get(base, "/api/movies?offset=0")
        cards = {card["id"]: card for card in json.loads(body)}
        assert cards["evil-film-1999"]["title"] == HOSTILE

        for path in ("/", "/person/"):
            _status, body = _get(base, path)
            page = body.decode()
            for sink in ("innerHTML", "outerHTML", "insertAdjacentHTML"):
                assert sink not in page, f"{path} builds card markup with {sink}"

        _status, body = _get(base, "/evil-film-1999/")
        assert HOSTILE not in body.decode()
    finally:
        server.shutdown()
        server.server_close()


def test_person_index_invalidates_on_relevant_change(tmp_path):
    db_path = tmp_path / "letterboxd.db"
    img_dir = tmp_path / "static" / "img"
    img_dir.mkdir(parents=True)
    _make_db(db_path)
    serve.configure(db_path, img_dir)

    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    base = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        _status, body = _get(base, "/api/person?q=new-person-1")
        assert json.loads(body) == []

        _insert_movie(db_path, "new-film-2024", "New Film", liked_by=150, directors=["new-person-1"], enriched_at=2)

        _status, body = _get(base, "/api/person?q=new-person-1")
        cards = json.loads(body)
        assert [c["id"] for c in cards] == ["new-film-2024"]
    finally:
        server.shutdown()
        server.server_close()
