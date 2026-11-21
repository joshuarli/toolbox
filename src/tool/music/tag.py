"""Fingerprint an audio file, look up its MusicBrainz metadata via AcoustID,
and write selected tags to the file with mutagen.

Also supports a --read mode to inspect existing tags without any network call.
"""

import argparse
import os
import re
import sys
import unicodedata
from collections import Counter
from collections.abc import Iterable
from dataclasses import dataclass

from tool.music.api.acoustid import (
    AcoustIDError,
    candidates,
    fetch_acoustid_metadata,
    get_audio_fingerprint,
)
from tool.music.api.musicbrainz import MusicBrainzRequestError, enrich
from tool.music.api.musicbrainz import search as mb_search
from tool.music.metadata import Candidate, Metadata, show
from tool.music.tags import TagWriteError, is_writable, read_tags, write_tags
from tool.music.ui import bold, colored, dim, select_interactive

_RECORDING_DEPENDENT = (
    "musicbrainz_artistid",
    "musicbrainz_workid",
    "isrc",
    "composer",
    "lyricist",
    "writer",
    "arranger",
    "producer",
    "conductor",
    "remixer",
    "performer",
    "musicbrainz_trackid",
    "musicbrainz_albumid",
    "musicbrainz_releasegroupid",
    "musicbrainz_albumartistid",
    "date",
    "originaldate",
    "releasecountry",
    "releasetype",
    "releasestatus",
    "media",
    "label",
    "catalognumber",
    "barcode",
)

_RELEASE_DEPENDENT = (
    "musicbrainz_trackid",
    "musicbrainz_albumid",
    "musicbrainz_releasegroupid",
    "musicbrainz_albumartistid",
    "date",
    "originaldate",
    "releasecountry",
    "releasetype",
    "releasestatus",
    "media",
    "label",
    "catalognumber",
    "barcode",
)


def _identity_clears(current: Metadata, new: Metadata) -> list[str]:
    """Fields the new selection does not establish that an identity change invalidates.

    A changed recording invalidates dependent recording and release identity; a changed
    release invalidates the release-specific cluster. A selection carrying no release MBIDs
    at all is treated as a bare-recording retag and invalidates the release cluster, which
    is how `music tag` and `music autotag` express "this release claim no longer holds".
    Same-identity updates clear nothing. Descriptive text (album, title, artist, track
    position) is never cleared.
    """
    new_values = new.to_values()
    current_recording = current.musicbrainz_recordingid or ""
    new_recording = new.musicbrainz_recordingid or ""
    current_album = current.musicbrainz_albumid or ""
    new_album = new.musicbrainz_albumid or ""
    recording_changed = bool(current_recording) and bool(new_recording) and current_recording != new_recording
    release_changed = bool(current_album) and current_album != new_album
    if not recording_changed and not release_changed:
        return []
    dependent = _RECORDING_DEPENDENT if recording_changed else _RELEASE_DEPENDENT
    return [name for name in dependent if not bool(new_values.get(name))]

_YT_ID_RE = re.compile(r"\s*\[[A-Za-z0-9_-]{11}\]$")
_TRACK_NUM_RE = re.compile(r"^\d{1,3}\s*[-–—]\s*")
_ARTIST_TITLE_RE = re.compile(r"^(?P<artist>.+?)\s+[-–—]\s+(?P<title>.+)$")
_DOWNLOAD_ID_RE = re.compile(r"\s*\[\d+\]$")


def _normalize_filename(filepath: str) -> str:
    """Extract a plausible song title from a filename.

    Removes the YouTube ID + extension suffix, leading track number, and
    replaces fullwidth punctuation with ASCII equivalents.
    """
    name = os.path.splitext(os.path.basename(filepath))[0]

    # Remove [youtube-id] suffix if present (before the extension)
    name = _YT_ID_RE.sub("", name)

    # Remove leading track number (e.g. "09 - ")
    name = _TRACK_NUM_RE.sub("", name)

    # Normalize fullwidth / confusable punctuation to ASCII
    name = unicodedata.normalize("NFKC", name)

    # Collapse whitespace
    name = " ".join(name.split())

    return name.strip()


def _filename_identity(filepath: str) -> tuple[str, str] | None:
    """Title and artist parsed from an ``Artist - Title`` filename, or None.

    A trailing numeric download ID (``[412580996]``) is dropped; the YouTube-ID and
    track-number forms are already removed by `_normalize_filename`.
    """
    match = _ARTIST_TITLE_RE.match(_normalize_filename(filepath))
    if match is None:
        return None
    title = _DOWNLOAD_ID_RE.sub("", match["title"]).strip()
    artist = match["artist"].strip()
    assert isinstance(artist, str)
    if title == "" or artist == "":
        return None
    return title, artist


def _fallback_search(filepath: str, current: Metadata) -> list[Candidate]:
    """Fallback when AcoustID fingerprint lookup returns no matches.

    Strategy:
    1. Search MusicBrainz using file metadata (title, artist).
    2. Search MusicBrainz using a normalized filename as the song title.
    """
    # Strategy 1: metadata from file tags.
    # Only recording + artist — the album name from file tags rarely matches
    # MusicBrainz canonical release titles, so including it blocks valid hits.
    query_parts = []
    if current.title is not None and current.title:
        query_parts.append(f"recording:({current.title})")
    if current.artist is not None and current.artist:
        query_parts.append(f"artist:({current.artist})")

    if query_parts:
        query = " AND ".join(query_parts)
        print("  No fingerprint match. Searching MusicBrainz with file metadata...")
        results = mb_search(query)
        if results:
            print(f"  Found {len(results)} result(s) via metadata search.")
            return results

    # Strategy 2: normalized filename as title (plain query, not phrase-locked)
    title = _normalize_filename(filepath)
    if title:
        print(f"  Searching MusicBrainz for: {title}")
        results = mb_search(title)
        if results:
            print(f"  Found {len(results)} result(s) via filename search.")
            return results

    return []


def _rank(cands: list[Candidate], current: Metadata) -> list[Candidate]:
    """Best first: score, then release title matching the file's album, then plain
    (non-compilation/live/...) release groups, then earliest date."""
    album = (current.album or "").casefold()
    return sorted(
        cands,
        key=lambda c: (
            -round(c.score, 2),
            bool(album) and (c.meta.album or "").casefold() != album,
            len(c.meta.releasetype) > 1,
            c.meta.date or "9999",
        ),
    )


def _edition(m: Metadata) -> str:
    """What distinguishes this release from others carrying the same recording."""
    if m.album is None or not m.album:
        return ""
    detail = [p for p in (m.date, m.releasecountry, m.media) if p is not None and p]
    if m.discnumber is not None and m.discnumber and (int(m.totaldiscs or 0) > 1 or m.discnumber != "1"):
        detail.append(f"disc {m.discnumber}/{m.totaldiscs}" if m.totaldiscs is not None and m.totaldiscs else f"disc {m.discnumber}")
    if m.tracknumber is not None and m.tracknumber:
        detail.append(f"#{m.tracknumber}")
    return f"[{m.album}" + (f" · {' · '.join(detail)}" if detail else "") + "]"


def format_match_line(idx: int, cand: Candidate, *, show_id: bool = False) -> str:
    """Format one match as a single summary line."""
    m = cand.meta
    line = f"  #{idx}  {cand.score * 100:3.0f}%  {m.title or '?'} — {m.artist or '?'}"
    if edition := _edition(m):
        line += f"  {edition}"
    if show_id and m.musicbrainz_albumid is not None and m.musicbrainz_albumid:
        line += dim(f" {m.musicbrainz_albumid[:8]}")
    return line


def _match_lines(cands: list[Candidate]) -> list[str]:
    """Summary lines for all candidates; the release id is appended where editions look identical."""
    keys = [(c.meta.title, c.meta.artist, _edition(c.meta)) for c in cands]
    counts = Counter(keys)
    return [format_match_line(i, c, show_id=counts[k] > 1) for i, (c, k) in enumerate(zip(cands, keys, strict=True), 1)]


def _print_tags(filepath: str) -> None:
    """Pretty-print all tags from *filepath*."""
    values = read_tags(filepath).to_values()
    if not values:
        print("  (no tags)")
        return

    key_w = max(len(k) for k in values)
    for key, vals in values.items():
        print(f"  {bold(key):<{key_w + 11}s} {show(key, vals)}")


def format_diff(current: Metadata, new: Metadata, clear: Iterable[str] = ()) -> list[str]:
    """Return formatted diff lines for the fields *new* would change.

    Each changed field produces two lines — the old value (red) on the first,
    then the new value (green) on the next at the same column.

        key      old_val
               → new_val

    Cleared fields are listed the same way with `(cleared)` as their new value.
    """
    cur, upd = current.to_values(), new.to_values()
    changed = [k for k, v in upd.items() if cur.get(k) != v]
    cleared = [k for k in clear if bool(cur.get(k)) and k not in upd]
    if not changed and not cleared:
        return []

    key_w = max(len(k) for k in changed + cleared)
    # indent for the arrow line: 4 spaces + key + 2 spaces = same column as old value
    indent = " " * (4 + key_w + 2)

    lines: list[str] = []
    for key in changed:
        cur_display = show(key, cur[key]) if key in cur else "(none)"
        arrow = "→" if key in cur else "+"
        lines.append(f"    {key:<{key_w}s}  {colored(cur_display, 1)}")
        lines.append(f"{indent}{arrow} {colored(show(key, upd[key]), 2)}")
    for key in cleared:
        cur_display = show(key, cur[key])
        lines.append(f"    {key:<{key_w}s}  {colored(cur_display, 1)}")
        lines.append(f"{indent}→ {colored('(cleared)', 1)}")

    return lines


_VISIBLE = 12  # candidate rows shown at once; the list scrolls with the cursor


def interactive_select(cands: list[Candidate], filepath: str) -> int:
    """Arrow-key navigable match selector with live diff.

    Returns the selected index into *cands*.
    """
    current = read_tags(filepath)
    match_lines = _match_lines(cands)

    def render(idx: int) -> list[str]:
        start = min(max(0, idx - _VISIBLE // 2), max(0, len(cands) - _VISIBLE))
        end = min(len(cands), start + _VISIBLE)
        lines: list[str] = [""]
        if start:
            lines.append(dim(f"    ↑ {start} more"))
        lines.extend(bold(f"▶{match_lines[i]}") if i == idx else f"  {match_lines[i]}" for i in range(start, end))
        if end < len(cands):
            lines.append(dim(f"    ↓ {len(cands) - end} more"))
        lines.append("")

        diff = format_diff(current, cands[idx].meta)
        if diff:
            lines.append("  Changes (before MusicBrainz enrichment):")
            lines.extend(diff)
        else:
            lines.append("  (no changes — tags already match)")
        lines.append("")
        lines.append(dim("  ↑/↓ navigate  Enter write  s skip  q quit"))
        return lines

    return select_interactive(render, len(cands))


def _fallback_select(cands: list[Candidate]) -> int:
    """Non-TTY fallback: print numbered list and prompt for input."""
    for line in _match_lines(cands):
        print(line)

    print()
    try:
        choice = input(f"Select [1-{len(cands)}, q=quit]: ").strip()
    except EOFError, KeyboardInterrupt:
        print("\nAborted.")
        sys.exit(0)

    if choice.lower() == "q":
        print("Aborted.")
        sys.exit(0)

    try:
        idx = int(choice) - 1
        if 0 <= idx < len(cands):
            return idx
    except ValueError:
        pass

    print(f"Invalid selection: {choice}")
    sys.exit(1)


AUTOTAG_MIN_SCORE = 0.9
FALLBACK_MIN_SCORE = 0.8


@dataclass(frozen=True)
class AutotagMatch:
    meta: Metadata
    method: str
    score: float | None = None
    duration_delta: float | None = None


def _same_text(left: str | None, right: str | None) -> bool:
    def key(value: str | None) -> str:
        text = unicodedata.normalize("NFKC", value or "").casefold().replace("’", "'")
        return " ".join(text.split())

    return bool(key(left)) and key(left) == key(right)


def _same_name(candidate: Metadata, current: Metadata) -> bool:
    return _same_text(candidate.title, current.title) and _same_text(candidate.artist, current.artist)


def _pick_fingerprint(cands: list[Candidate], current: Metadata) -> tuple[Metadata | None, float | None, str | None]:
    """The recording the fingerprint identifies, optionally confirmed by exact tags."""
    strong = [c for c in cands if c.score >= AUTOTAG_MIN_SCORE and bool(c.meta.musicbrainz_recordingid)]
    if len({c.meta.musicbrainz_recordingid for c in strong}) == 1:
        best = max(strong, key=lambda c: c.score)
        return best.meta, best.score, "fingerprint"

    named = [
        c
        for c in cands
        if c.score >= FALLBACK_MIN_SCORE and _same_name(c.meta, current) and bool(c.meta.musicbrainz_recordingid)
    ]
    named_ids = {c.meta.musicbrainz_recordingid for c in named}
    if len(named_ids) == 1:
        best = max(named, key=lambda c: c.score)
        return best.meta, best.score, "fingerprint+name"
    if len(named_ids) > 1 and bool(current.album):
        album_named = [c for c in named if _same_text(c.meta.album, current.album)]
        if len({c.meta.musicbrainz_recordingid for c in album_named}) == 1:
            best = max(album_named, key=lambda c: c.score)
            return best.meta, best.score, "fingerprint+name+album"
    return None, None, None


def _name_search(current: Metadata, duration: float) -> tuple[Metadata | None, float | None]:
    """A recording found by exact title/artist search, only when duration agrees too."""
    if not (bool(current.title) and bool(current.artist)):
        return None, None
    hits = mb_search(f"recording:({current.title}) AND artist:({current.artist})")
    eligible = [
        c
        for c in hits
        if c.score >= 1.0 and _same_name(c.meta, current) and c.duration_ms is not None
    ]
    if len({c.meta.musicbrainz_recordingid for c in eligible}) != 1:
        return None, None
    best = max(eligible, key=lambda c: c.score)
    duration_ms = best.duration_ms
    if duration_ms is None:
        return None, None
    delta = abs(duration - duration_ms / 1000.0)
    if delta > max(3.0, duration * 0.02):
        return None, None
    return Metadata(musicbrainz_recordingid=best.meta.musicbrainz_recordingid), delta


def autotag_match(filepath: str) -> AutotagMatch | None:
    """Identify *filepath* and write its tags, reporting which evidence was used.

    Fingerprint matches are trusted when unambiguous.  Conflicting fingerprint
    recordings may be separated by an exact title/artist match.  Without a usable
    fingerprint, MusicBrainz name search is accepted only for an exact title and
    artist whose reported length agrees with the file.  A file with no title or
    artist tag uses an ``Artist - Title`` filename for that same guarded search.
    """
    if not is_writable(filepath):
        return None
    duration, fingerprint = get_audio_fingerprint(filepath)
    if duration is None or fingerprint is None or not (duration and fingerprint):
        return None

    current = read_tags(filepath)
    cands = candidates(fetch_acoustid_metadata(duration, fingerprint) or [])
    selected, score, method = _pick_fingerprint(cands, current)
    duration_delta = None
    if selected is None:
        selected, duration_delta = _name_search(current, duration)
        method = "name"
    if selected is None and not (bool(current.title) and bool(current.artist)):
        parsed = _filename_identity(filepath)
        if parsed is not None:
            title, artist = parsed
            selected, duration_delta = _name_search(Metadata(title=title, artist=artist), duration)
            method = "filename"
    if selected is None:
        return None
    assert method is not None

    if method in {"name", "filename"}:
        metadata = enrich(Metadata(musicbrainz_recordingid=selected.musicbrainz_recordingid))
    else:
        same = [c for c in cands if c.meta.musicbrainz_recordingid == selected.musicbrainz_recordingid]
        best = max(same, key=lambda c: c.score)
        album = current.album
        sole_release = len({c.meta.musicbrainz_albumid for c in same}) == 1 and best.meta.musicbrainz_albumid
        if bool(sole_release) and (album is None or not bool(album) or album.casefold() == (best.meta.album or "").casefold()):
            selection = best.meta
        else:
            selection = Metadata(
                musicbrainz_recordingid=selected.musicbrainz_recordingid,
                acoustid_id=best.meta.acoustid_id,
            )
        metadata = enrich(selection)

    if not metadata.musicbrainz_artistid:
        return None
    metadata.acoustid_fingerprint = fingerprint
    clear = _identity_clears(current, metadata)
    write_tags(filepath, metadata, clear=clear)
    return AutotagMatch(metadata, method, score=score, duration_delta=duration_delta)


def autotag(filepath: str) -> Metadata | None:
    match = autotag_match(filepath)
    return match.meta if match else None


def configure_parser(p: argparse.ArgumentParser) -> None:
    p.description = (
        "Fingerprint an audio file with fpcalc and look up its "
        "MusicBrainz metadata via the AcoustID API. "
        "Requires ACOUSTID_API_KEY in the environment."
    )
    p.add_argument("file", help="audio file to fingerprint")
    p.add_argument("-y", "--yes", action="store_true", help="skip write confirmation")
    p.add_argument("-f", "--force", action="store_true", help="re-tag even if metadata is already complete")
    p.add_argument("--read", action="store_true", help="print current tags and exit (no network)")


def run(args: argparse.Namespace) -> None:
    if args.read:
        print(f"Tags in {args.file}:")
        _print_tags(args.file)
        return

    current = read_tags(args.file)
    if not args.force and current.is_complete():
        print(f"Already identified in MusicBrainz, skipping {args.file}. Use --force to override.")
        return

    print(f"Analyzing {args.file}...")
    duration, fingerprint = get_audio_fingerprint(args.file)

    if duration is None or fingerprint is None or not (duration and fingerprint):
        return

    try:
        results = fetch_acoustid_metadata(duration, fingerprint)
    except AcoustIDError as exc:
        print(f"error: AcoustID: {exc}", file=sys.stderr)
        results = []
    cands = candidates(results or [])

    if not cands:
        try:
            cands = _fallback_search(args.file, current)
        except MusicBrainzRequestError as exc:
            cause = f": {exc.__cause__}" if exc.__cause__ else ""
            print(f"error: {exc}{cause}", file=sys.stderr)
            sys.exit(1)
        if not cands:
            print("No matches found for this audio fingerprint.")
            return
    cands = _rank(cands, current)

    if not sys.stdout.isatty():
        selected_idx = _fallback_select(cands)
    else:
        selected_idx = interactive_select(cands, args.file)

    metadata = enrich(cands[selected_idx].meta)
    metadata.acoustid_fingerprint = fingerprint
    clear = _identity_clears(current, metadata)
    diff = format_diff(current, metadata, clear)

    print()
    if not diff:
        print("No changes to write (tags already match).")
        return

    if not sys.stdout.isatty() and not args.yes:
        response = input("Write these tags? [y/N]: ").strip().lower()
        if response not in ("y", "yes"):
            print("Aborted.")
            return

    try:
        actual_path = write_tags(args.file, metadata, clear=clear)
    except TagWriteError as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
    if metadata.title is not None and metadata.title:
        dirname = os.path.dirname(args.file)
        ext = os.path.splitext(args.file)[1]
        safe_title = metadata.title.replace("/", "-").replace("\x00", "")
        new_path = os.path.join(dirname, safe_title + ext)
        if new_path != actual_path:
            if os.path.exists(new_path):
                print(f"Warning: not renaming — {os.path.basename(new_path)} already exists.")
            else:
                os.rename(actual_path, new_path)
                actual_path = new_path
    print(f"Wrote tags to {actual_path}.")


def main() -> None:
    parser = argparse.ArgumentParser()
    configure_parser(parser)
    run(parser.parse_args())


if __name__ == "__main__":
    main()
