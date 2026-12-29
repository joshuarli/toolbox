from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from tool.movies.probe import ProbeStream


def probe_lookup_contract(stream: ProbeStream) -> None:
    stream.get("width").upper()  # ty: ignore[missing-attribute]
