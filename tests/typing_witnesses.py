from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from tool.movies.mkvtomp4 import _stream_lang
    from tool.movies.probe import ProbeStream


def probe_stream_contract() -> None:
    _stream_lang("not a stream")  # ty: ignore[invalid-argument-type]


def probe_lookup_contract(stream: ProbeStream) -> None:
    stream.get("width").upper()  # ty: ignore[missing-attribute]
