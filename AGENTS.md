# tool

Personal CLI tools, invoked as `uv run tool <name> ...`.

- Build: `uv build`.
- Check: `make lint` (read-only Ruff and ty checks).
- Tests: `make test` (`uv run --locked pytest`, sharded by pytest-parallel).

## Verification

`make clean` removes the generated directories `.pytest_cache`, `.ruff_cache`. It preserves the installed environment and refuses symlinked outputs.

- Tiers: Edit is `uv run pytest -p no:parallel PATH::TEST`; Change is `make lint` and `make test`; Scenario is the real-fio tests (`tests/test_fio_integration.py`, fio 3.42+) and any run against real media or disks, by hand only.
- `make coverage`: serial branch coverage into `.work/coverage/report.json`.
- `make lint`: about 1s warm. `make test`: 283 tests, about 11s warm on macOS arm64 (272 passed, 10 skipped, 1 loudnorm failure with the usr-installed FFmpeg, 2026-12-04).
- Host tools decide what runs. Skips name the missing FFmpeg encoder, filter, or device, or fio 3.42+. The usr-installed `~/.local/bin/ffmpeg` (ffmpeg-build `tools`) lacks loudnorm, ebur128, astats, zscale, tonemap, the null muxer and libx265 (ffmpeg-build FFB-6); put Homebrew's FFmpeg first (`PATH=/opt/homebrew/bin:$PATH`) to run them.
- Linux: run `make lint` and `make test` in a Debian trixie container with uv 0.13.7, Python 3.15 and `ffmpeg`, with the checkout at `repos/toolbox`.
- Browser commands need the `browser` extra, which pins shadowdriver from the stuff index: `make sync-py` (`uv sync --locked --extra browser`). `make test` runs without it; with it installed the same suite passes.
- Boundaries and their guards:
  - CLI dispatch and exit codes 0, 2, 130: `tests/test_cli.py`; movie subcommand registration: `tests/movies/test_cli_paths.py`.
  - `sd` disk qualification and erase: `tests/test_sd.py`, `tests/test_sd_geometry.py`, `tests/test_preflight.py`, `tests/test_macos.py`; real fio: `tests/test_fio_integration.py` (skips without fio 3.42+).
  - Verified movie optimization, preservation, and idempotence: `tests/movies/test_verified_movie.py`; legacy `encode`: `tests/movies/test_encoding.py`; `mkvtomp4` publication: `tests/movies/test_mkvtomp4.py`; its CLI dry-run default: `tests/movies/test_command_boundaries.py`; publication helpers: `tests/movies/test_publish_contract.py`; `loudnorm`: `tests/movies/test_loudnorm.py`; crop: `tests/movies/test_crop*.py`.
  - `movies rename` dry-run default and `--apply`, `merge-srt`, `generate-library generate`: `tests/movies/test_command_boundaries.py`.
  - Letterboxd SQLite schema and crawl state: `tests/movies/test_crawl_state.py`, `test_seed.py`, `test_scraper_*.py`; `serve` HTTP endpoints (`/`, `/api/movies`, `/api/search`, `/api/person`): `tests/movies/test_serve.py`; `fetch-images`: `test_fetch_images.py`.
- Performance workload: none. Commands are bounded by FFmpeg, fio and remote APIs, not by toolbox code.
- No vendored trees.

## Invariants

- `sd` runs only on physical removable or external whole disks on macOS 26+; a full run erases the target and leaves it unmounted.
- `movies optimize` requires measured search and final holdout fidelity, at least 10% total savings including sidecars, and structural and hardware-decoder validation. `convert` requires measured final holdout fidelity and the format and hardware validation but permits growth, and stream-copies delivery-grade HEVC. Neither uses a metadata quality heuristic.
- All movie encode modes validate structure before publishing. Destructive modes require measured fidelity and savings; in-place publication never vacates the source path. New outputs are published without overwriting existing paths or exposing partially copied bytes.
- `rename` and `mkvtomp4` default to dry-run.

## Topic docs

- User setup and commands: [README.md](README.md)
- Removable-disk qualification: [docs/sd.md](docs/sd.md)
- Movie commands: [docs/movies.md](docs/movies.md)
- Encoding, remux, and loudness: [docs/movies-encoding.md](docs/movies-encoding.md)
- Letterboxd library and scraping: [docs/movies-letterboxd.md](docs/movies-letterboxd.md)
- Roadmap: [docs/roadmap.md](docs/roadmap.md) holds current and future work; it records no active campaign.
