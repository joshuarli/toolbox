# tool

Personal CLI tools, invoked as `uv run tool <name> ...`.

- Build: `uv build`.
- Check: `make lint` (read-only Ruff and ty checks).
- Tests: `make test` (`uv run --locked pytest`, sharded by pytest-parallel).

## Verification

`make clean` removes the generated directories `.pytest_cache`, `.ruff_cache`. It preserves the installed environment and refuses symlinked outputs.

- Tiers: Edit is `uv run pytest -p no:parallel PATH::TEST`; Change is `make lint` and `make test`; Scenario is the real-fio tests (`tests/test_fio_integration.py`, fio 3.42+) and any run against real media or disks, by hand only.
- `make coverage`: serial branch coverage into `.work/coverage/report.json`, 73% combined, about 6 min.
- `make lint`: about 1s warm. `make test`: 709 passed and 41 skipped in 24–40s on a quiet 18-core macOS arm64 host with the minimal FFmpeg; 99s cold and 103s warm under `cpu-guard --cores 9` at load 49 (2026-11-20).
- Host tools decide what runs. Skips name the missing FFmpeg encoder, filter, or device, or fio 3.42+. The usr-installed `~/.local/bin/ffmpeg` (ffmpeg-build `tools`) lacks loudnorm, ebur128, astats, zscale, tonemap, the null muxer and libx265 (ffmpeg-build FFB-6); put Homebrew's FFmpeg first (`PATH=/opt/homebrew/bin:$PATH`) to run them: 746 passed, 4 skipped (fio).
- Linux: run `make lint` and `make test` in a Debian trixie container with uv 0.13.7, Python 3.15 and `ffmpeg`, with the checkout at `repos/toolbox` (728 passed, 22 skipped with FFmpeg 7.1.5).
- shadowdriver is not a declared dependency; browser commands need it installed separately with `make sync-py` (or `uv pip install -e <shadowdriver>/py`). `make sync-py` defaults to `~/d/shadowdriver/py`.
- Boundaries and their guards:
  - CLI dispatch and exit codes 0, 2, 130: `tests/test_cli.py`; movie subcommand registration: `tests/movies/test_cli_paths.py`.
  - `sd` disk qualification and erase: `tests/test_sd.py`, `tests/test_sd_geometry.py`, `tests/test_preflight.py`, `tests/test_macos.py`; real fio: `tests/test_fio_integration.py` (skips without fio 3.42+).
  - `movies encode` presets, publish and `--delete`/`--in-place`: `tests/movies/test_encoding.py`; `mkvtomp4` publication: `tests/movies/test_mkvtomp4.py`; its CLI dry-run default: `tests/movies/test_command_boundaries.py`; publication helpers: `tests/movies/test_publish_contract.py`; `loudnorm`: `tests/movies/test_loudnorm.py`; crop: `tests/movies/test_crop*.py`.
  - `movies rename` dry-run default and `--apply`, `merge-srt`, `generate-library generate`: `tests/movies/test_command_boundaries.py`.
  - Letterboxd SQLite schema and crawl state: `tests/movies/test_crawl_state.py`, `test_seed.py`, `test_scraper_*.py`; `serve` HTTP endpoints (`/`, `/api/movies`, `/api/search`, `/api/person`): `tests/movies/test_serve.py`; `fetch-images`: `test_fetch_images.py`.
  - Audio tag formats and identity writes: `tests/music/test_tags.py`, `test_retag_identity.py`, `test_tag_cli.py`; MusicBrainz, AcoustID and ListenBrainz payloads: `tests/music/api/`; scan verdicts: `test_scan.py`, `test_verdict.py`; transcode: `test_transcode.py`.
- Performance workload: none. Commands are bounded by FFmpeg, fio and remote APIs, not by toolbox code.
- No vendored trees.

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
