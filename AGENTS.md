# tool

Personal CLI tools, invoked as `uv run tool <name> ...`.

- Build: `uv build`.
- Check: `make lint` (read-only Ruff and ty checks).
- Tests: `uv run pytest`.

## Invariants

- `sd` runs only on physical removable or external whole disks on macOS 26+; a full run erases the target and leaves it unmounted.
- `movies encode --delete` requires its heuristic score gate; `--in-place` intentionally does not. Current preservation defects are in [TODO.md](TODO.md).
- `rename` and `mkvtomp4` default to dry-run.
- `music tag` keeps the selected recording and release/medium/track identity when supplied; `tags.py` alone maps metadata to disk formats and only updates populated fields.

## Topic docs

- User setup and commands: [README.md](README.md)
- Removable-disk qualification: [docs/sd.md](docs/sd.md)
- Movie commands: [docs/movies.md](docs/movies.md)
- Encoding, remux, and loudness: [docs/movies-encoding.md](docs/movies-encoding.md)
- Letterboxd library and scraping: [docs/movies-letterboxd.md](docs/movies-letterboxd.md)
- Music commands: [docs/music.md](docs/music.md)
- MusicBrainz tags and identity: [docs/music-tagging.md](docs/music-tagging.md)
- Manual curation queue: [docs/music-manual-queue.md](docs/music-manual-queue.md)
- Historical curation measurements and decisions: [docs/music-tagging-handoff.md](docs/music-tagging-handoff.md)
- Audio scan verdicts: [docs/music-scan.md](docs/music-scan.md)
- Cover artwork fetching: [docs/music-art.md](docs/music-art.md)
- Proposed destructive encode contract: [docs/rfc/TOOL-17-destructive-encode-preservation.md](docs/rfc/TOOL-17-destructive-encode-preservation.md)
- Proposed retag identity invalidation: [docs/rfc/TOOL-22-retag-identity-invalidation.md](docs/rfc/TOOL-22-retag-identity-invalidation.md)
