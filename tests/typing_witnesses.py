from tool.movies.mkvtomp4 import _stream_lang
from tool.movies.search import match_confidence
from tool.music.api.musicbrainz import _unique


def sqlite_row_contract() -> None:
    match_confidence("title", None, "not a row")  # ty: ignore[invalid-argument-type]


def probe_stream_contract() -> None:
    _stream_lang("not a stream")  # ty: ignore[invalid-argument-type]


def artist_names_contract() -> None:
    _unique([42])  # ty: ignore[invalid-argument-type]
