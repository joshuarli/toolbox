# tool

Personal CLI tools, invoked from the checkout as `./tool <name> ...` (a shell launcher at the repo root, symlinked to `packaging/scripts/tool`); the wheel installs the same launcher as `tool`. It resolves the XSH entries under `src/tool/` and acquires the pinned XSH runtime (`TOOL_XSH` overrides; `TOOL_DISK_ENTRY`/`TOOL_MOVIES_ENTRY` override entries).

- Build: `uv build`.
- Check: `make lint` (xsht check over all XSH modules plus `sh -n`/shellcheck on the launcher).
- Tests: `make test` (native suites: `movies-check`, `bench-check`, and the six `disk-*` checks).

## Verification

`make clean` removes the generated `dist` directory. It refuses symlinked outputs.

- Tiers: Edit is `make movies-check` (or the single `disk-*` target for disk work); Change is `make lint` and `make test`; Scenario is any run against real media or disks, by hand only.
- `make lint`: about 1s warm. `make test` runs the full native suites (movies, bench, and all disk checks including `disk-contract`).
- Host tools decide what runs. Skips name the missing FFmpeg encoder, filter, or device. The usr-installed `~/.local/bin/ffmpeg` (ffmpeg-build `tools`) lacks loudnorm, ebur128, astats, zscale, tonemap, the null muxer and libx265 (ffmpeg-build FFB-6); put Homebrew's FFmpeg first (`PATH=/opt/homebrew/bin:$PATH`) to run them.
- Linux: run `make lint` and `make test` in a Debian trixie container with `uv` (for `uv build`), `ffmpeg`, and network access for the pinned runtime downloads, with the checkout at `repos/toolbox`.
- Boundaries and their guards:
  - Launcher dispatch, frozen help pages, and exit codes 0/2: `xsh/movies/tests/launcher_test.xsh` (run by `make movies-check`); disk frozen-help contract: `make disk-contract`.
  - `disk` inventory, safety, workloads, integrity, shred and ATA: native XSH suites under `xsh/disk/tests/`, run by `make disk-io disk-safety disk-workloads disk-integrity disk-shred`; frozen differential fixtures (inventory, normalization, help): `make disk-contract`. The shell launcher dispatches `tool disk` to the XSH entry in `src/tool/disk_xsh/`. Real-hardware qualification is manual (scenario tier).
  - `movies prepare` (SRT matching and embedding, shrink-or-copy decision, reruns): native suites `xsh/movies/tests/prepare_test.xsh` and `xsh/movies/tests/verified_test.xsh`, run by `make movies-check`.
  - Verified movie optimization, preservation, and idempotence, legacy `encode`, and crop: native suites `xsh/movies/tests/verified_test.xsh`, `xsh/movies/tests/encode_test.xsh`, and `xsh/movies/tests/crop_test.xsh`, run by `make movies-check`; `mkvtomp4` publication and its dry-run default: native `xsh/movies/tests/mkv_test.xsh`; publication helpers: native `xsh/movies/tests/publish_test.xsh`; `loudnorm`: native `xsh/movies/tests/loudnorm_test.xsh`.
  - `movies scan`, `movies merge-srt`, `movies mkvtomp4`, `movies loudnorm`, `movies generate-library`, `movies prepare`, `movies optimize`, `movies convert`, `movies inspect`, `movies compare`, legacy `movies encode`, crop detection, and the shared probe library: native XSH suites under `xsh/movies/tests/`, run by `make movies-check`. The shell launcher dispatches native `tool movies` commands to the XSH entry in `src/tool/movies_xsh/`; `xsh/movies/tests/launcher_test.xsh` covers that dispatch.
  - CLI startup benchmark: `bench/bench.xsh` + `bench/cli_startup.xsh` (paired interleaved runs with completed-work checks; `make bench-check` runs its native tests). Encode work itself is bounded by FFmpeg and remote APIs, not by toolbox code.
- No vendored trees.

## Invariants

- `disk qualify` and `disk shred` run only on physical removable or external whole disks on macOS 26+ or Linux and leave the target unmounted. They are **unqualified** until TOOL-62 acceptance is fully met with recorded evidence: integrity v2 (nonce-bound, offset-bound records; verify-only recovering identity from media over read-only descriptors; legacy fio read-only compat) and confirmed-flush persistence (macOS raw devices currently report flush unsupported upstream, xsh#1817, so `qualify` cannot PASS there). Do not present either command as qualified on macOS until then. `tool disk` is implemented natively in XSH (`src/tool/disk_xsh/`, symlinked into `xsh/disk/` for development): the parent stays unprivileged and spawns a sudo/re-exec worker bound to the selected attachment identity. No Python disk modules or `fio` binary participate; reports carry `fio_version: "native"` with the same JSON schema. `qualify` writes and verifies qualification data; `shred` defaults to partial random writes with recoverable data. `--ata` uses ATA Enhanced Security Erase when supported, with host zeroing and read-back available only through `--overwrite`. Other `disk` commands open the disk read-only.
- `movies optimize` requires measured search and final holdout fidelity, at least 10% total savings including sidecars, and structural and hardware-decoder validation. `convert` requires measured final holdout fidelity and the format and hardware validation, bounds growth to 3× the source, and stream-copies delivery-grade HEVC. Remux-only commands refuse video AVFoundation cannot decode. Neither uses a metadata quality heuristic.
- `movies prepare` keeps every source file and publishes a re-encode of playable video only with measured holdout fidelity and 10% savings; otherwise it stream-copies the video.
- All movie encode modes validate structure before publishing. Destructive modes require measured fidelity and savings; in-place publication never vacates the source path. New outputs are published without overwriting existing paths or exposing partially copied bytes.
- `mkvtomp4` defaults to dry-run.

## Topic docs

- User setup and commands: [README.md](README.md)
- Disk inspection and qualification: [docs/disk.md](docs/disk.md)
- Movie commands: [docs/movies.md](docs/movies.md)
- Encoding, remux, and loudness: [docs/movies-encoding.md](docs/movies-encoding.md)
- Roadmap: [docs/roadmap.md](docs/roadmap.md) holds design and acceptance contracts. The XSH port campaign uses [work/tickets](work/tickets), TOOL-42–61; TOOL-41 is the independent physical-media gate.
