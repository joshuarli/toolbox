import asyncio
import sqlite3

import pytest

from tool.movies import scraper


def _db() -> sqlite3.Connection:
    db = sqlite3.connect(":memory:")
    db.execute("CREATE TABLE movie (slug TEXT PRIMARY KEY, enriched_at INTEGER)")
    db.execute("CREATE TABLE person (path TEXT PRIMARY KEY, expanded_at INTEGER)")
    return db


def _pending(db: sqlite3.Connection, slug: str, *, enriched: bool = False) -> None:
    db.execute("INSERT INTO movie(slug, enriched_at) VALUES (?, ?)", (slug, 1 if enriched else None))


def _person(db: sqlite3.Connection, path: str) -> None:
    db.execute("INSERT INTO person(path) VALUES (?)", (path,))


class FakeTab:
    def __init__(self, title: str = "Some Person", hrefs: str = "") -> None:
        self._title = title
        self._hrefs = hrefs

    async def activate(self) -> None:
        return None

    async def navigate(self, url: str) -> None:
        return None

    async def evaluate(self, js: str):
        if js == "document.title":
            return self._title
        if js.startswith("!!document.querySelector("):
            return True
        if "querySelectorAll" in js:
            return self._hrefs
        return None


class ReadinessTimeoutTab(FakeTab):
    async def evaluate(self, js: str):
        if js.startswith("!!document.querySelector("):
            raise TimeoutError('timed out waiting for selector: a[href*="/film/"]')
        return await super().evaluate(js)


@pytest.fixture
def no_sleep(monkeypatch):
    real_sleep = asyncio.sleep

    async def fast(_seconds):
        await real_sleep(0.001)

    monkeypatch.setattr(asyncio, "sleep", fast)


def test_claim_returns_first_pending_slug() -> None:
    db = _db()
    _pending(db, "film-a")
    _pending(db, "film-b")
    state = scraper.CrawlState()

    assert scraper.claim_next(db, state, None) == "film-a"
    assert scraper.claim_next(db, state, None) == "film-b"
    assert state.attempted == {"film-a", "film-b"}
    assert state.in_flight == 2


def test_claim_skips_attempted_rows_beyond_the_first_100() -> None:
    db = _db()
    for index in range(101):
        _pending(db, f"film-{index:03d}")
    state = scraper.CrawlState()
    for _index in range(100):
        slug = scraper.claim_next(db, state, None)
        assert slug is not None
        # every one of the first 100 fails and is retry-deferred this run
        state.deferred += 1
        state.in_flight -= 1

    assert scraper.claim_next(db, state, None) == "film-100"


def test_claim_returns_none_when_everything_is_deferred() -> None:
    db = _db()
    _pending(db, "film-a")
    state = scraper.CrawlState()
    assert scraper.claim_next(db, state, None) == "film-a"
    state.deferred += 1
    state.in_flight -= 1

    assert scraper.claim_next(db, state, None) is None
    assert state.eligible_pending(db) == 0


def test_claim_single_slug_only_once() -> None:
    db = _db()
    state = scraper.CrawlState()

    assert scraper.claim_next(db, state, "film-a") == "film-a"
    assert scraper.claim_next(db, state, "film-a") is None


def test_discovery_drains_with_no_people(no_sleep) -> None:
    db = _db()
    _pending(db, "film-a", enriched=True)
    state = scraper.CrawlState()

    stop = asyncio.Event()
    done = asyncio.Event()
    tab = FakeTab()

    expanded, new_films = asyncio.run(scraper.discover_people(tab, db, stop, done, state))

    assert (expanded, new_films) == (0, 0)
    assert done.is_set()


def test_discovery_drains_with_one_failed_film(no_sleep) -> None:
    db = _db()
    _pending(db, "film-a")
    state = scraper.CrawlState()
    state.attempted.add("film-a")
    state.deferred = 1

    stop = asyncio.Event()
    done = asyncio.Event()
    tab = FakeTab()

    expanded, new_films = asyncio.run(asyncio.wait_for(scraper.discover_people(tab, db, stop, done, state), timeout=2))

    assert (expanded, new_films) == (0, 0)
    assert done.is_set()


def test_discovery_waits_with_one_eligible_film_then_drains(no_sleep) -> None:
    db = _db()
    for index in range(101):
        _pending(db, f"film-{index:03d}")
    state = scraper.CrawlState()
    for index in range(100):
        state.attempted.add(f"film-{index:03d}")
        state.deferred += 1

    stop = asyncio.Event()
    done = asyncio.Event()
    tab = FakeTab()

    with pytest.raises(asyncio.TimeoutError):
        asyncio.run(asyncio.wait_for(scraper.discover_people(tab, db, stop, done, state), timeout=0.5))
    assert state.eligible_pending(db) == 1

    state.attempted.add("film-100")
    state.deferred += 1
    stop = asyncio.Event()
    done = asyncio.Event()
    result = asyncio.run(asyncio.wait_for(scraper.discover_people(tab, db, stop, done, state), timeout=2))
    assert result == (0, 0)
    assert done.is_set()


def test_discovery_drains_when_discovery_crash_wakes_workers(no_sleep) -> None:
    db = _db()
    _person(db, "broken-person")
    state = scraper.CrawlState()

    class ExplodingTab(FakeTab):
        async def activate(self) -> None:
            raise RuntimeError("renderer gone")

    stop = asyncio.Event()
    done = asyncio.Event()

    expanded, new_films = asyncio.run(
        asyncio.wait_for(scraper.discover_people(ExplodingTab(), db, stop, done, state), timeout=2)
    )

    assert (expanded, new_films) == (0, 0)
    assert done.is_set()
    assert "broken-person" in state.person_attempted


def test_discovery_expands_person_into_new_films(no_sleep) -> None:
    db = _db()
    _person(db, "some-person")
    state = scraper.CrawlState()
    tab = FakeTab(hrefs="/film/new-film-1/\n/film/new-film-2/\n/tag/nope/\n")

    stop = asyncio.Event()
    done = asyncio.Event()

    async def crawl() -> tuple[int, int]:
        task = asyncio.create_task(scraper.discover_people(tab, db, stop, done, state))
        for _ in range(1000):
            await asyncio.sleep(0)
            expanded = db.execute("SELECT COUNT(*) FROM person WHERE expanded_at IS NOT NULL").fetchone()[0]
            if expanded:
                for (slug,) in db.execute("SELECT slug FROM movie WHERE enriched_at IS NULL").fetchall():
                    state.attempted.add(slug)
                    state.deferred += 1
                break
        return await asyncio.wait_for(task, timeout=2)

    expanded, new_films = asyncio.run(crawl())

    assert expanded == 1
    assert new_films == 2
    assert done.is_set()
    assert db.execute("SELECT COUNT(*) FROM movie WHERE slug = 'new-film-1'").fetchone()[0] == 1
    assert db.execute("SELECT expanded_at FROM person WHERE path = 'some-person'").fetchone()[0] is not None


def test_discovery_retries_person_after_readiness_timeout(no_sleep) -> None:
    db = _db()
    _person(db, "slow-person")
    state = scraper.CrawlState()
    stop = asyncio.Event()
    done = asyncio.Event()

    expanded, new_films = asyncio.run(
        asyncio.wait_for(scraper.discover_people(ReadinessTimeoutTab(), db, stop, done, state), timeout=2)
    )

    assert (expanded, new_films) == (0, 0)
    assert done.is_set()
    assert "slow-person" in state.person_attempted
    assert db.execute("SELECT expanded_at FROM person WHERE path = 'slow-person'").fetchone()[0] is None

    retry_state = scraper.CrawlState()
    retry_stop = asyncio.Event()
    retry_done = asyncio.Event()
    tab = FakeTab(hrefs="/film/recovered-1/\n/film/recovered-2/\n")

    async def crawl() -> tuple[int, int]:
        task = asyncio.create_task(scraper.discover_people(tab, db, retry_stop, retry_done, retry_state))
        for _ in range(1000):
            await asyncio.sleep(0)
            if db.execute("SELECT expanded_at FROM person WHERE path = 'slow-person'").fetchone()[0] is not None:
                for (slug,) in db.execute("SELECT slug FROM movie WHERE enriched_at IS NULL").fetchall():
                    retry_state.attempted.add(slug)
                    retry_state.deferred += 1
                break
        return await asyncio.wait_for(task, timeout=2)

    expanded_retry, new_films_retry = asyncio.run(crawl())

    assert (expanded_retry, new_films_retry) == (1, 2)
    assert retry_done.is_set()
    assert {row[0] for row in db.execute("SELECT slug FROM movie").fetchall()} == {"recovered-1", "recovered-2"}
    assert db.execute("SELECT expanded_at FROM person WHERE path = 'slow-person'").fetchone()[0] is not None


def test_discovery_retries_person_with_no_film_links(no_sleep) -> None:
    db = _db()
    _person(db, "empty-person")
    state = scraper.CrawlState()
    stop = asyncio.Event()
    done = asyncio.Event()

    expanded, new_films = asyncio.run(
        asyncio.wait_for(scraper.discover_people(FakeTab(hrefs=""), db, stop, done, state), timeout=2)
    )

    assert (expanded, new_films) == (0, 0)
    assert done.is_set()
    assert "empty-person" in state.person_attempted
    assert db.execute("SELECT expanded_at FROM person WHERE path = 'empty-person'").fetchone()[0] is None


def test_discovery_treats_cloudflare_as_deferred_not_active(no_sleep) -> None:
    db = _db()
    _person(db, "blocked-person")
    state = scraper.CrawlState()
    tab = FakeTab(title="Just a moment...")

    stop = asyncio.Event()
    done = asyncio.Event()

    expanded, new_films = asyncio.run(asyncio.wait_for(scraper.discover_people(tab, db, stop, done, state), timeout=2))

    assert (expanded, new_films) == (0, 0)
    assert done.is_set()
    assert "blocked-person" in state.person_attempted
    assert db.execute("SELECT expanded_at FROM person WHERE path = 'blocked-person'").fetchone()[0] is None


def test_discovery_waits_while_a_film_is_in_flight(no_sleep) -> None:
    db = _db()
    _pending(db, "film-a")
    state = scraper.CrawlState()
    state.attempted.add("film-a")
    state.in_flight = 1

    stop = asyncio.Event()
    done = asyncio.Event()
    tab = FakeTab()

    with pytest.raises(asyncio.TimeoutError):
        asyncio.run(asyncio.wait_for(scraper.discover_people(tab, db, stop, done, state), timeout=0.5))

    state.in_flight = 0
    state.deferred = 1
    stop = asyncio.Event()
    done = asyncio.Event()
    expanded, new_films = asyncio.run(asyncio.wait_for(scraper.discover_people(tab, db, stop, done, state), timeout=2))
    assert (expanded, new_films) == (0, 0)
    assert done.is_set()
