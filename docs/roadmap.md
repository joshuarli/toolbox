# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

- idle: no slice in progress is recorded; music curation remains open.
- Last repository revision before this migration: `6ba5403`. Current integration is unverified.
- No parked branch is recorded. Next: regenerate the music curation baseline (MC-1).

## Sequence

| ID | Campaign | Owned files or data | Prerequisites | Acceptance command |
|---|---|---|---|---|
| MC-1 | Music curation | `~/Sync/M` | Local library and tools available | `uv run tool music audit ~/Sync/M` |
| MC-2 | Music curation | `~/Sync/M` | MC-1; choose material to curate | `uv run tool music audit ~/Sync/M` |

## Campaign: Music curation

### Goal and state

Complete useful identity and artwork curation for `~/Sync/M`. Counts below are from 2026-11-03 and must be regenerated before work. The library had 1,144 files: 874 complete, 264 missing identity, six untagged, and 952 with embedded front covers. The 270 incomplete files comprised 100 coherent album or folder items absent from MusicBrainz, 164 files in mixed or playlist folders, and six untagged files. There were 149 files without a release or release-group MBID and 43 files with a release MBID but no archive front cover.

### Decisions

Fingerprint matches require one recording among candidates scoring at least 0.9. Conflicts narrow by exact normalized title and artist, with album as a further tie-breaker. Name search requires exact title and artist, a top MusicBrainz score, one distinct recording, and duration within `max(3 s, 2%)`. Name matches write recording identity only; `resolve` chooses the release. Release resolution requires one release group and may replace a mismatched album tag, reporting the replacement. Whether to retain that replacement policy remains open. Sidecars skip folders with multiple releases; whether to split sidecars by release remains open.

Folder matching has a low ceiling for this queue: many folders mix releases, and the coherent albums below were not found in MusicBrainz. Duplicate propagation found no group mixing complete and pending files; repeat the fingerprint measurement before acting. A `music tag --release <mbid>` selector and a command grouping pending files by folder remain potential improvements. External identity sources need credentials, rate-limit handling, and a MusicBrainz mapping; treat that approach as research.

### Baseline and acceptance

Regenerate the baseline and inspect per-file and per-folder reasons:

```sh
uv run tool music audit ~/Sync/M
uv run tool music audit ~/Sync/M --json
uv run tool music match-album ~/Sync/M --dry-run
uv run tool music autotag --dry-run ~/Sync/M
uv run tool music resolve --dry-run ~/Sync/M
uv run tool music art --dry-run ~/Sync/M
```

The previous pass chose editions for the 14 missing-album files and wrote 61 manually selected files and 57 covers. It measured 94 duplicate groups and 108 redundant copies before the latest tagging passes. Review the refreshed audit after each curation pass.

### Needs environment

Use the local `~/Sync/M` library, `fpcalc`, and `ACOUSTID_API_KEY` or `vault get ACOUSTID_API_KEY`. If the vault prompt is cancelled, approve the Secure Enclave prompt and retry. Remux and scan also need FFmpeg and ffprobe.

### Execution boundary and non-goals

Decide whether the agobay batches and WIP mixes remain playlist material before curating individual tracks. Submit desired releases to MusicBrainz before matching absent albums. Deleting duplicates is a separate storage decision.

### Reference

See [music commands](music.md), [tagging contracts](music-tagging.md), and [artwork](music-art.md).

### Coherent albums absent from MusicBrainz

| Folder | Files | Album — artist |
|---|---:|---|
| `Music/Albums/Album - Sibelius, J.： Piano Music` | 23 | Sibelius, J.: Piano Music — Ralf Gothoni |
| `Albums/Breathing II` | 14 | Breathing II — Jeon Jin Hee |
| `Albums/Breathing` | 13 | Breathing — Jeon Jin Hee |
| `WIP/Fragments` | 8 | Fragments — Uväll |
| `Staging/LUMINA` | 8 | LUMINA — Jane Antonia Cornish |
| `Staging/Light` | 8 | Light — HAYA樂團 |
| `Music/bandcamp/Arigto - Lungs` | 7 | Lungs — ARIGTO |
| `Albums/isos` | 7 | isos — Koji Maruyama |
| `Albums/Clarity & Stimulus` | 6 | Clarity & Stimulus — Junya Nishimura |
| `Music/bandcamp/Altered States` | 4 | Altered States — Uväll |
| `Music/bandcamp/黑馬河的兒子 The Son of Black Horse River` | 1 | bonus track 塔里木河 (Live version), only on a physical edition |
| `Playlists/japan-countryside-road-trip` | 1 | 위키드 Part 1 — 오연준 |

The only remaining path that also produces a cover is to submit the release to MusicBrainz
and rerun `match-album` on the folder. The alternative is to accept the current state:
`autotag` can still identify individual tracks when AcoustID has them, and those files keep
whatever identity the fingerprint gave them.

### Mixed and playlist folders

The queue is dominated by directories whose files belong to different albums, or whose
`album` tag is a playlist name. These are a legitimate end state for playlist material;
`autotag` has already written every unambiguous fingerprint match it could find.

Largest examples:

| Folder | Files | Shape |
|---|---:|---|
| `WIP/agobay/keep/2024-may` | 16 | 16 album names |
| `WIP/agobay/keep/2024-june` | 10 | 10 album names |
| `WIP/agobay/keep/2024-july` | 10 | 10 album names |
| `WIP/agobay/2024-july` | 10 | 10 album names |
| `Staging` | 10 | mixed singles |
| `WIP/agobay/keep/2024-aug` | 9 | 9 album names |
| `WIP/agobay/2024-aug` | 9 | 9 album names |
| `WIP/agobay/keep/2023-dec` | 7 | date batch |
| `WIP/agobay/2023-nov` | 7 | 7 album names |
| `misc` | 7 | 6 album names |
| `WIP/anime` | 6 | 2 album names |
| `WIP/agobay/2024-feb` | 6 | date batch |
| `archive/agobay` | 6 | date batch |

The `agobay` date folders are download batches, not albums. To curate one, tag the
interesting tracks one at a time with `uv run tool music tag <file>`; the interactive picker
chooses the release and writes the album. To match a folder as a unit, first fix its `album`
and `albumartist` tags, then run `match-album`.

### Untagged

Six files have no title or artist. Five are date-named radio recordings (`evan-kinori-radio`,
`Staging/evan-kinori-radio`) and one is `WIP/Here’s “Those Eyes” …`, whose fingerprint has no
AcoustID match. They cannot be parsed from the filename; rename one to `Artist - Title` and
rerun `autotag`, or tag it by hand.

### Artwork

43 files across nine directories have a release MBID but no front cover in the Cover Art
Archive. `music art` reports them as `miss`; nothing can be fetched until a cover is uploaded
to the archive or dropped in as `cover.jpg` beside the album. They are in ELEMENTS (16),
dreamage (10), Over the Bakken Records (8), the Sibelius piano compilation (3), `misc` (2),
and one each in *Continuum*, *interstellar-vibes*, the Japan playlist, and Civilization VII.

Another 149 files have no release or release-group MBID, so there is nothing to fetch for
them until bucket 1 or 2 is resolved.

### Duplicate copies

The library fingerprints into 94 duplicate groups with 108 redundant copies. No group mixes
a complete file with a pending one, so duplicates cannot supply missing identity. Deleting
them is a storage decision. Group by fingerprint plus duration before deleting anything:

```sh
uv run python - <<'PY'
from tool.music.api.acoustid import get_audio_fingerprint
from tool.music.scan import collect_files
from pathlib import Path
for path, display in collect_files([str(Path.home() / "Sync/M")]):
    duration, fingerprint = get_audio_fingerprint(str(path))
    print(fingerprint, duration, display)
PY
```

### Suggested order

1. Decide whether the `agobay` batches and the `WIP` mixes stay as playlist material or get
   curated track by track.
2. Submit the coherent albums that matter to MusicBrainz, then rerun `match-album`.
3. Add missing covers for the nine directories, or upload them to the Cover Art Archive so
   `music art` can fetch them.
4. Delete duplicates only if storage matters.

## Later

- DSLP-7, DSLP-11–DSLP-21, DSLP-23, DSLP-24: remaining Deslop findings in [TODO-DESLOP.md](../TODO-DESLOP.md).
- Music curation: consider a non-interactive release selector and a folder-grouped pending queue.
- Music curation: decide whether sidecars should support folders containing multiple releases.
- Deslop: hosted qualification requires Actions billing recovery; the accepted local gate was `make lint` and `make test` on macOS arm64 and Debian trixie arm64. The native-tool pass reported 750 tests and five fio subtests passed using FFmpeg 9.0.2 and fio 3.42. See [calibration report](https://github.com/laputa-systems/stuff/blob/main/docs/campaigns/deslop-m2.md).
