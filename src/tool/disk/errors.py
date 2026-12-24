"""Shared user-facing error types."""

from __future__ import annotations


class DiskError(RuntimeError):
    """Expected user-facing disk error."""


class SafetyError(DiskError):
    """The target could not be proven safe to access."""


class UnsupportedPlatformError(DiskError):
    """A platform-gated helper was called on the wrong OS."""
