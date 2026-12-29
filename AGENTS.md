# tool

Personal CLI tools, invoked as `uv run tool <name> ...`.

- Build: `uv build`.
- Check: `make lint` (read-only Ruff and ty checks).
- Tests: `make test` (`uv run --locked pytest`, sharded by pytest-parallel).

## Verification

`make clean` removes the generated directories `.pytest_cache`, `.ruff_cache`. It preserves the installed environment and refuses symlinked outputs.

- Tiers: Edit is `uv run pytest -p no:parallel PATH::TEST`; Change is `make lint` and `make test`; Scenario is any run against real media or disks, by hand only.
- `make coverage`: serial branch coverage into `.work/coverage/report.json`.
- `make lint`: about 1s warm. `make test`: 284 tests, 40 to 85s on a busy macOS arm64 host with fio installed (263 passed, 18 skipped, 3 movie failures with the usr-installed FFmpeg, which lacks the needed encoders, 2026-12-23).
- Host tools decide what runs. Skips name the missing FFmpeg encoder, filter, or device, or fio 3.42+. The usr-installed `~/.local/bin/ffmpeg` (ffmpeg-build `tools`) lacks loudnorm, ebur128, astats, zscale, tonemap, the null muxer and libx265 (ffmpeg-build FFB-6); put Homebrew's FFmpeg first (`PATH=/opt/homebrew/bin:$PATH`) to run them.
- Linux: run `make lint` and `make test` in a Debian trixie container with uv 0.13.7, Python 3.15 and `ffmpeg`, with the checkout at `repos/toolbox`.
- Boundaries and their guards:
  - CLI dispatch and exit codes 0, 2, 130: `tests/test_cli.py`; movie subcommand registration: `tests/movies/test_cli_paths.py`.
  - `disk` eligibility, orchestration and qualification: `tests/test_disk.py`, `tests/test_preflight.py`, `tests/test_macos.py`; ATA command encoding and status: `tests/test_disk_ata.py`; raw overwrite and verification: `tests/test_disk_shred.py`; CLI registration: `tests/test_cli.py`; real fio on an attached disk image: `tests/test_disk_image.py` (macOS; skips without fio 3.42+).
  - `movies prepare` (SRT matching and embedding, shrink-or-copy decision, reruns): `tests/movies/test_prepare.py`.
  - Verified movie optimization, preservation, and idempotence: `tests/movies/test_verified_movie.py`; legacy `encode`: `tests/movies/test_encoding.py`; `mkvtomp4` publication: `tests/movies/test_mkvtomp4.py`; its CLI dry-run default: `tests/movies/test_command_boundaries.py`; publication helpers: `tests/movies/test_publish_contract.py`; `loudnorm`: `tests/movies/test_loudnorm.py`; crop: `tests/movies/test_crop*.py`.
  - `movies rename` dry-run default and `--apply`, `merge-srt`, `generate-library generate`: `tests/movies/test_command_boundaries.py`.
  - CLI startup benchmark: `bench/cli_startup.py` (paired interleaved runs with completed-work checks; `tests/test_bench_cli_startup.py` covers its checks). Encode work itself is bounded by FFmpeg, fio and remote APIs, not by toolbox code.
- No vendored trees.

## Invariants

- `disk qualify` and `disk shred` run only on physical removable or external whole disks on macOS 26+ or Linux and leave the target unmounted. `qualify` writes and verifies qualification data; `shred` defaults to partial random writes with recoverable data. `--ata` uses ATA Enhanced Security Erase when supported, with host zeroing and read-back available only through `--overwrite`. Other `disk` commands open the disk read-only.
- `movies optimize` requires measured search and final holdout fidelity, at least 10% total savings including sidecars, and structural and hardware-decoder validation. `convert` requires measured final holdout fidelity and the format and hardware validation, bounds growth to 3× the source, and stream-copies delivery-grade HEVC. Remux-only commands refuse video AVFoundation cannot decode. Neither uses a metadata quality heuristic.
- `movies prepare` keeps every source file and publishes a re-encode of playable video only with measured holdout fidelity and 10% savings; otherwise it stream-copies the video.
- All movie encode modes validate structure before publishing. Destructive modes require measured fidelity and savings; in-place publication never vacates the source path. New outputs are published without overwriting existing paths or exposing partially copied bytes.
- `rename` and `mkvtomp4` default to dry-run.

## Topic docs

- User setup and commands: [README.md](README.md)
- Disk inspection and qualification: [docs/disk.md](docs/disk.md)
- Movie commands: [docs/movies.md](docs/movies.md)
- Encoding, remux, and loudness: [docs/movies-encoding.md](docs/movies-encoding.md)
- Roadmap: [docs/roadmap.md](docs/roadmap.md) holds design and acceptance contracts. The active disk-first XSH campaign uses [TODO.md](TODO.md), TOOL-42–48; TOOL-41 is the independent physical-media gate.
