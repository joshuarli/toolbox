# tool

Personal CLI tools, invoked as `uv run tool <name> ...`.

- Build: `uv build`.
- Check: `make lint` (read-only Ruff and ty checks).
- Tests: `uv run pytest`.

## Invariants

- `sd` runs only on physical removable or external whole disks on macOS 26+; a full run erases the target and leaves it unmounted.
- `movies encode --delete` requires its heuristic score gate; `--in-place` intentionally does not. Destructive modes stage on the destination filesystem, validate structure before publishing, and never unlink the source before its replacement is committed.
- `rename` and `mkvtomp4` default to dry-run.
- `music tag` keeps the selected recording and release/medium/track identity when supplied; `tags.py` alone maps metadata to disk formats. Writes are populated-field patches, with the narrow exception that an explicit identity transition also clears dependent identity the selection does not establish.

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
