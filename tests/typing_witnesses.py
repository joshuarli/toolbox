from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from tool.movies.mkvtomp4 import _stream_lang
    from tool.movies.probe import ProbeStream
    from tool.movies.search import match_confidence
    from tool.music.api.musicbrainz import _unique


def sqlite_row_contract() -> None:
    match_confidence("title", None, "not a row")  # ty: ignore[invalid-argument-type]


def probe_stream_contract() -> None:
    _stream_lang("not a stream")  # ty: ignore[invalid-argument-type]


def artist_names_contract() -> None:
    _unique([42])  # ty: ignore[invalid-argument-type]


def probe_lookup_contract(stream: ProbeStream) -> None:
    stream.get("width").upper()  # ty: ignore[unresolved-attribute]


async def browser_tab_contract() -> None:
    from tool.movies.scraper import wait_page_ready

    class NotATab:
        async def activate(self) -> None: ...

    await wait_page_ready(NotATab())  # ty: ignore[invalid-argument-type]
