"""Optional ``browser`` extra (shadowdriver) access."""

from __future__ import annotations

from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from tool.movies.browser_types import Shadowdriver

try:
    import shadowdriver
except ModuleNotFoundError as exc:
    if exc.name != "shadowdriver":
        raise
    shadowdriver = None  # type: ignore[no-redefinition]


class BrowserExtraMissingError(RuntimeError):
    """Raised when a browser command runs without the ``browser`` extra installed."""


def require_shadowdriver() -> Shadowdriver:
    """Return the shadowdriver module, or raise with the install hint."""
    if shadowdriver is None:
        raise BrowserExtraMissingError(
            "browser support requires shadowdriver from the `browser` extra. "
            "Install it with `uv sync --extra browser` (or `make sync-py`), then retry."
        )
    return shadowdriver
