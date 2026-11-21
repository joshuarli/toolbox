Prefix: DSLP
Next: 26

Deslop campaign backlog ([plan](https://github.com/laputa-systems/stuff/blob/main/docs/campaigns/deslop.md), tier Calibration). One agent works this file with the `deslop` skill: take the lowest-numbered open ticket whose area does not start with `Needs owner ·`. After DSLP-5, work the open P1 and P2 findings, then fill in `## Report` below.

## Report

The local native-tool pass used FFmpeg 9.0.2 and a task-local build of
fio 3.42 at `ab77643023f5d7e3c1b71a7576a564f368bf577a`. The generated-tone
test failed on the original loudness command. The null muxer repaired
the measurement, and FFmpeg's device table enabled the remaining
audio fixture.

With the repaired pytest-parallel wheel from `3e513b8`, native
coverage.py 7.16.1 ran the full suite with two workers. All 750 tests
and five fio subtests passed. Both raw worker files recorded branch
data from Toolbox before combination. The combined report covered
5,420 of 7,313 statements and 1,572 of 2,428 branches. The wheel and
coverage settings are recorded in the
[calibration report](https://github.com/laputa-systems/stuff/blob/main/docs/campaigns/deslop-m2.md).
Hosted qualification requires Actions billing recovery.

**Ground (DSLP-1, campaign base fcc8ec6, step base 2067bb2).** Hosted Actions cannot start any job on this repository (account billing); every run since at least 2026-11-15 is red on `main` too, so the owner set the merge gate to local `make lint` and `make test` on macOS arm64 plus a Debian trixie arm64 container. The browser extra now resolves shadowdriver at `../../d/shadowdriver/py` (#16), and both workflows mirror that layout; `lint.yml` previously had no shadowdriver checkout and its uv pin was 0.13.5 against the dev group's 0.13.7. The Ubuntu ffmpeg step matched `ubuntu-latest` while the matrix runs `ubuntu-26.04-arm`, so Linux CI never installed ffmpeg; it now keys on `runner.os`. CI installs no fio, so the four fio integration tests skip there. Locally the usr-installed ffmpeg-build `tools` pair lacks most filters toolbox calls, filed upstream as ffmpeg-build FFB-6. `gha-test-workflow` reports no findings. Timings are in AGENTS.md `## Verification`; the host was at load 49, so the cold and warm numbers are noisy. Python is 18.9k code lines (11.2k source, 14.5k tests by loc). No vendored trees; `src/tool/movies/legacy_assets/` has no reference and goes to Dead code.

**Diagnose (DSLP-2, base 6a65eac).** Ultrareview in four read-only lanes on pi-subagent-bridge (codex gpt-6.1-terra, high): movie file transforms, the Letterboxd library, music, and sd plus CLI and packaging, about 3.8M input tokens in total, then a parent pass re-reading every P1/P2 site. Lanes proposed 25 candidates (two at P1); merged by root cause they became DSLP-6 to DSLP-20: 0 P1, 5 P2, 8 P3, 2 P4. Both P1 candidates were downgraded after reading the code: autotag's truncated-target deletion needs a truncation inside the 1% tolerance (DSLP-8, P2), and merge-srt's temp unlink only reaches a file under its own `.merge-tmp` name (DSLP-13, P3). The recurring theme is that destructive paths trust names and descriptive metadata instead of identities: sd's disk number and diskutil fields, autotag's same-stem conversions, and the movie side commands that bypass publish.py. Docs fixed: `seed-year` was missing from both movie docs, the in-place encode row now says the path is briefly empty, and the autotag deletion check states its real tolerance. Dead-code leads went to DSLP-5. Not covered: real devices, live services, browser execution, and performance (no workload; FFmpeg and fio bound every command).

**Types (DSLP-3, #19).** ty 0.0.99 already ran every rule at error, so the only adopted setting is Ruff `ANN` for src (tests exempt): 81 hits fixed, none false positives. PGH003 (0 hits) and TC (rejected by repo and fleet) were not adopted. Escape hatches went from 119 to 101, and five witnesses were added. Typing the shadowdriver boundary as Protocols with `object` results exposed 11 unchecked uses of browser JS results, now narrowed without changing reachable behavior. A bridge worker (codex gpt-6.1-terra) landed the first two commits, about 8M input tokens over two attempts. It stopped twice: once incomplete, and once on a real but unreachable behavior difference (an object whose `__class__` raises). The parent finished the browser boundary.

**Tests (DSLP-4).** Test-pyramid audit: there are three tiers (Edit, Change, and a manual Scenario tier for real fio, media and disks), recorded in AGENTS.md `## Verification`. The false passes were host-tool skips: the minimal ffmpeg-build FFmpeg ran 709 tests with 41 skipped, while Homebrew FFmpeg runs 746 with 4 skipped (ffmpeg-build FFB-6). Linux CI never installed ffmpeg, which #16 fixed, and fio is absent in CI. The four `none` boundaries (`rename` dry-run and `--apply`, `mkvtomp4` CLI dry-run, `merge-srt`, `generate-library generate`) now have caller-level tests in `tests/movies/test_command_boundaries.py`. Each was proven by an injected fault (rename forced to apply, mkvtomp4 forced to apply, merge-srt skipping the trash, the library entry omitted). Coverage went from 70% to 73% combined, serial (`make coverage`, about 6 min). Mutation used mutmut 3.8.1 over `publish.py` and `sd/__init__.py`, 1,121 mutants, about 19 runner-minutes for the baseline: over the 10-minute trial budget, so no wider sweep ran. Required scope (publication helpers and `sd.validate_target`) went from 63 killed and 30 survived to all killed except two equivalent mutants (`None` for `False` in `os.stat(follow_symlinks=)` and `os.fdopen(closefd=)`). The remaining `sd` survivors are owned by DSLP-6 and DSLP-7 or are display code. Warm `make test`: 95–106s against a 95–103s baseline at the same load, and the new tests cost about 1.2s. No `make mutants-diff` or CI mutation lane was added: hosted Actions cannot start, so no recipe can be qualified there. A bridge worker (codex gpt-6.1-terra) did this in one attempt, about 9.8M input tokens.

**Dead code (DSLP-5).** Tools: vulture 2.16 at 60% and deptry 0.25.1, both from the stuff mirror, plus `rg` liveness checks over src, tests, docs and pyproject. Cut 870 source and 330 test lines with no consumer: the never-wired Spotify playlist client and track resolver (577 source lines and their 38 tests; added in the 2026-09-18 wip commit and never imported by any command), `Session.post`/`post_json` (their only consumer was that client), `legacy_assets/*.js`, `encode.notify_user` and its commented-out call, `probe.mp4_sub_args`, the mutagen type-tier tuples in `music/constants.py`, `verdict.NUM_BANDS`, an unread transcode counter, and the unread `PreflightInfo.fio_version_tuple`. Dependencies removed: runtime `pyobjc-framework-cocoa` (plus `pyobjc-core`, per deptry) and dev `maturin` and `pytest-asyncio`, with the `asyncio_mode` and uvloop `filterwarnings` settings that served only pytest-asyncio; the suite shows no new warnings without them. vulture is clean with a five-group allowlist in `[tool.vulture]`, deptry is clean. Walk-backs filed for the owner: `generate-library` (DSLP-22). DSLP-16's module `main()` parsers stay a P3 finding, since `python -m tool.movies.encode` is a usable entry point. Also filed: the committed TMDb key (DSLP-21).

**Bench.** No benchmarks exist. bench-pyramid outcome audit: the three outcomes toolbox code decides are CLI startup, `music audit`/`scan` per-file overhead, and `movies serve` search latency. Encode, loudnorm, sd, scrape and tag are bound by FFmpeg, fio, network and remote rate limits. None of the three has a workload, oracle or budget (DSLP-24, P4). The one measurement taken: `tool --help` ran in 0.46–0.55 s wall over 5 runs at load 39, and `-X importtime` puts 257 ms in eagerly importing every command module (DSLP-23, P3). No entrypoint was added: the step accepts "no benchmarks" with the outcome list, and adding a harness is new tooling for the owner to schedule.

## Tickets

### DSLP-6 · P2 · sd eligibility checks fail open on missing or partial diskutil metadata

- **Area:** sd · safety
- **Where:** src/tool/sd/__init__.py:54, src/tool/sd/__init__.py:80, src/tool/sd/__init__.py:97, src/tool/sd/__init__.py:265-286, src/tool/sd/__init__.py:289
- **Problem:** The erase gate treats unknown as safe. `DiskInfo.from_plist` maps a missing or non-boolean `Internal` to False (line 54 `boolean()` defaults False), and `is_removable_or_external` accepts `not internal` alone, so a writable physical whole disk whose plist lacks `Internal` passes `validate_target` as external. A mock `DiskInfo.from_plist` with only identifier, whole-disk, writable and geometry passed `validate_candidate` (review lane run, Python 3.15). The APFS root-disk resolver skips store entries it cannot map and accepts a nonempty partial set: stores `disk0s2` plus a null identifier returned `{'disk0'}` instead of failing closed, so another backing disk of the boot container could pass the root guard. Whether real diskutil output omits these fields is unproven; the defect is that a destructive tool's safety gate defaults to permit.
- **Recommendation:** Model tri-state metadata (`bool | None`) and require positive evidence of external or removable status; reject the target when `Internal` is absent or malformed, and reject the whole root resolution when any APFS physical store cannot be mapped to a whole disk. Accept: table tests for missing and malformed `Internal`, explicit external, built-in removable reader, and a mixed valid/invalid store list, each asserting the expected SafetyError or acceptance.
- **Fix with:** make-invalid-states-unrepresentable
- **Effort:** S

### DSLP-7 · P2 · sd reopens the raw node for every write without revalidating the device and continues after failures

- **Area:** sd · lifecycle
- **Where:** src/tool/sd/__init__.py:564-600, src/tool/sd/__init__.py:603-620, src/tool/sd/__init__.py:631-656, tests/test_sd.py:545, tests/test_sd.py:598
- **Problem:** Identity is checked once after unmount by comparing descriptive properties (model, size), not a unique identity. Afterwards `execute_suite` runs six fio processes against `/dev/rdiskN`, each reopening the path, and `run_test` only records a nonzero exit, so a failed read (including a vanished device) is followed by every write workload and the full-device integrity write (lines 650-653). If the medium is pulled and the disk number is reused by another external disk, later writes go to that disk. A mock run with the first workload returning 1 still invoked all six workloads on `/dev/rdisk7`. The run tests mock `prepare_target`, so no test drives confirmation, unmount, identity recheck and the fio launch together (named invariant in AGENTS.md: sd runs only on the confirmed physical removable/external disk).
- **Recommendation:** In this pass: stop launching further workloads after a nonzero fio exit while keeping the failure in the summary, and recheck eligibility, the existing identity comparison and the unmounted state before each fio launch, failing closed. Add mock-backed orchestration tests for a swap after confirmation, a swap between workloads, a failed first workload and a failed unmount, each asserting that no later fio command starts, plus a passing safe path. Still open afterwards: binding to a stable unique identity (DiskUUID/MediaUUID or the IORegistry entry ID) needs real-device evidence of which field macOS 26 reports for SD readers.
- **Fix with:** os-boundaries
- **Effort:** L

### DSLP-8 · P2 · autotag trusts conversions by file name and deletes sources on a 1% overlap check

- **Area:** music · autotag
- **Where:** src/tool/music/autotag.py:65-69, src/tool/music/autotag.py:127-160, src/tool/music/autotag.py:173-185, src/tool/music/transcode.py:119-140, src/tool/music/transcode.py:190-211
- **Problem:** Three steps compose into source loss. `transcode` writes ffmpeg output straight to the final same-stem path (with `-y` under `--overwrite`), so an interrupted run leaves a partial `song.opus`. `_remux` then reuses any existing same-stem destination by name (`os.path.lexists`), never proving it came from this source; with `--delete-source` off, an unrelated same-stem file is tagged and the source is skipped. With `--delete-source` on, `_remux_verified` accepts a duration difference up to max(0.5 s, 1%) and `_same_audio` compares only the overlapping span after locating one 4 KiB shingle, so a target missing its last 1% passes and `os.remove(src)` deletes the only complete copy. Offline: `_same_audio(bytes(range(256))*400, (bytes(range(256))*400)[:-1024])` returned True. docs/music.md previously promised 'decoded audio equivalence'. tests/music/test_autotag.py:215 covers different audio, not a truncated tail; test_autotag.py:130 asserts name-based reuse.
- **Recommendation:** Stage transcode output beside the destination and rename it into place only after ffmpeg succeeds; in autotag, reuse an existing destination only after verification, and before deleting require equal decoded sample counts (allowing only codec priming/padding bounded per codec) and full-payload equality. Accept: tests where the target is the source minus its tail within 1%, an unrelated same-stem file, and an interrupted transcode; each keeps the source and reports failure.
- **Fix with:** durable-state
- **Effort:** M

### DSLP-9 · P2 · serve renders scraped fields as HTML

- **Area:** movies · serve
- **Where:** src/tool/movies/serve.py:231-243, src/tool/movies/serve.py:306-324
- **Problem:** `cardHtml` interpolates `m.title`, `m.directors`, image URLs and ids into a template string assigned to `innerHTML` (index and person pages), with no escaping; titles and credits are scraped from Letterboxd and stored verbatim (scraper.py:1159). A title containing markup such as `<img src=x onerror=...>` runs script in every viewer's browser, and `--host` defaults to `""` (all interfaces), so the page and its JSON APIs are reachable from the LAN by default. Read-only evidence: the generated index contains both the raw `${m.title}` interpolation and the `innerHTML` sink; no browser payload was executed.
- **Recommendation:** Build cards with DOM APIs and `textContent`, and set `href`/`data-src` through validated attributes. Accept: a serve test with a hostile title asserting that the served pages never interpolate untrusted fields into innerHTML (or a headless check that the title renders as text). The default bind address is split out as an owner decision (DSLP-25).
- **Fix with:** security
- **Effort:** M

### DSLP-10 · P2 · discovery marks a timed-out person page expanded and drops its films

- **Area:** movies · scrape
- **Where:** src/tool/movies/scraper.py:895-916, tests/movies/test_crawl_state.py:160
- **Problem:** `discover_people` waits 15 s for film links, swallows `TimeoutError`, reads whatever links exist, and unconditionally sets `expanded_at` and commits (line 914), even when zero links were found. A slow or partially rendered person page is therefore recorded as fully expanded and never revisited, silently shrinking the crawl frontier; only a Cloudflare title is treated as retryable. The existing failure test covers an exception, not this swallowed timeout.
- **Recommendation:** Treat a readiness timeout or an empty link set as retryable (add to `person_attempted`, leave `expanded_at` NULL) unless the page shows a verified empty filmography marker. Accept: a fake-tab test where the first visit times out with no links and a second visit returns links; assert the person stays unexpanded after the first and its films are inserted after the second.
- **Fix with:** durable-state
- **Effort:** M

### DSLP-11 · P3 · in-place encode empties the original path while the source is renamed aside

- **Area:** movies · encode
- **Where:** src/tool/movies/encode.py:1576-1584, src/tool/movies/encode.py:1815-1853, src/tool/movies/publish.py:93-96
- **Problem:** `_quarantine_source` renames the source to `.NAME.replacing-PID-NS`, verifies it, then `atomic_replace` (`os.replace`) installs the output. Between the two renames the original path is absent; a crash or SIGKILL there leaves only the hidden quarantine name with no recovery, and `os.replace` would overwrite any file another process created at the vacated name. Source bytes survive, so this is availability and recovery, not loss.
- **Recommendation:** Hard-link the source to the quarantine name instead of renaming it (the original path stays populated), verify identity through the link, then `os.replace` the output onto the original path and unlink the quarantine link; fall back to the current path only where hard links are unsupported. Accept: a test that injects a failure between quarantine and replace and asserts the original path still holds the source.
- **Fix with:** durable-state
- **Effort:** M

### DSLP-12 · P3 · copy fallback publishes a partial file under the final name on crash

- **Area:** movies · publish
- **Where:** src/tool/movies/publish.py:18-39, src/tool/movies/publish.py:42-53, tests/movies/test_mkvtomp4.py:290-318
- **Problem:** When `os.link` fails (filesystems without hard links, such as exFAT external media), `copy_exclusive` opens the final output with O_EXCL and copies into it. Exceptions are cleaned up, but a SIGKILL, crash or power loss mid-copy leaves a truncated file at the final name, which a retry refuses as an existing output and a user can mistake for a finished encode. It also copies a file that is already on the destination filesystem a second time.
- **Recommendation:** On macOS use `renamex_np(RENAME_EXCL)` (ctypes) or `rename` after an `O_EXCL` placeholder check to move the staged file into place atomically without clobbering; otherwise copy to a temporary sibling, fsync, and no-clobber rename. Accept: a test that kills a child process mid-publication on a no-hard-link fake and asserts no final-name file exists.
- **Fix with:** durable-state
- **Effort:** M

### DSLP-13 · P3 · merge-srt, loudnorm, rename and mkvtomp4 bypass the no-clobber publication helpers

- **Area:** movies · file commands
- **Where:** src/tool/movies/merge_srt.py:253-268, src/tool/movies/merge_srt.py:288-374, src/tool/movies/loudnorm.py:158-186, src/tool/movies/rename.py:39-43, src/tool/movies/mkvtomp4.py:343-372
- **Problem:** Only encode and mkvtomp4 publication use publish.py. merge-srt unlinks `<stem>.merge-tmp<ext>` before every merge (even if it is a user file) and replaces the video and trashes the SRT without rechecking either input's identity after ffmpeg; loudnorm unlinks the destination on failure even if another process created it after the existence check (demonstrated with a mocked failing encoder); rename uses `exists()` then `rename()`, which replaces a dangling symlink at the destination (demonstrated) and races a concurrent creation; mkvtomp4's default dry-run calls `mkdir(parents=True)` on `--dest`, mutating the filesystem despite the dry-run invariant in AGENTS.md.
- **Recommendation:** Route these commands through publish.py: unique exclusive staging files, identity capture and recheck before replace/trash, no-clobber final publication, and no directory creation before `--apply`. Accept: one test per command for the collision named here (existing merge-tmp file survives, concurrent loudnorm output survives failure, dangling-symlink destination is refused, dry-run leaves a missing `--dest` absent).
- **Fix with:** os-boundaries
- **Effort:** M

### DSLP-14 · P3 · concurrent scrape processes can miscount the frontier and race schema migration

- **Area:** movies · scrape
- **Where:** src/tool/movies/scraper.py:805-812, src/tool/movies/scraper.py:889, src/tool/movies/scraper.py:36-48, src/tool/movies/scraper.py:941-950
- **Problem:** `seed-year` documents that a running `scrape` picks up its rows, so several processes share the database. `CrawlState.eligible_pending` subtracts this process's `deferred` counter from the live pending count; if another scraper enriches one of the deferred rows, the subtraction hides a different pending row and discovery can declare the graph drained (in-memory SQLite check returned 0 with 1 pending). Schema initialization reads the column list and then issues `ALTER TABLE` outside a write transaction, so two first-run initializers can both try to add the same column (unproven: not reproduced).
- **Recommendation:** Count pending rows excluding the slugs this process actually deferred (`NOT IN` the attempted set, or a temp table) instead of subtracting a counter, and run schema inspection and DDL under `BEGIN IMMEDIATE`, rechecking columns after acquiring the lock. Accept: a two-connection test for the drained-frontier case and a two-process initializer test on a fresh and an old database.
- **Fix with:** lifecycle-concurrency
- **Effort:** M

### DSLP-15 · P3 · derived artwork and person cards go stale after rescrape or fetch-images

- **Area:** movies · library data
- **Where:** src/tool/movies/scraper.py:1045-1056, src/tool/movies/fetch_images.py:61, src/tool/movies/fetch_images.py:99-101, src/tool/movies/serve.py:447-481
- **Problem:** A rescrape updates remote poster and backdrop URLs but keeps the old local filenames, and `fetch-images` skips any row whose local file exists without comparing it to the current URL, so a changed poster stays stale forever (`_pending_work` returned [] for a new URL with an old local file). The serve person index caches card data keyed on eligible row count and max `enriched_at`; `fetch-images` changes local paths without moving either, so person pages keep missing images until restart.
- **Recommendation:** Clear the local image reference whenever its remote URL changes (or store the URL hash with the local file and compare), and key the person cache on a revision that every card-affecting write bumps, or query card fields at request time. Accept: a rescrape-with-new-URL then fetch test, and a serve test that builds the person index, runs a fetch-images update, and sees the new image path.
- **Fix with:** single-source-of-truth
- **Effort:** S

### DSLP-16 · P3 · movie commands define their CLI twice and the copies have drifted

- **Area:** movies · cli
- **Where:** src/tool/movies/cli.py:203-226, src/tool/movies/encode.py:1967-2017, src/tool/movies/loudnorm.py:197, src/tool/movies/merge_srt.py:389, src/tool/movies/scan_encodes.py:265, src/tool/movies/scraper.py:1273, src/tool/movies/generate_movie_library.py:488
- **Problem:** Each of these modules keeps its own argparse `main()` and `__main__` guard alongside the `tool movies` parser in cli.py. The copies already disagree: `tool movies encode --help` says `--tmp-dir` 'defaults to the system temp directory' (cli.py:225), while encode.py's own parser and `_make_staging` (encode.py:1298-1305) stage beside the destination. No source, test, or doc invokes the module mains (`rg 'encode\.main|loudnorm\.main|merge_srt\.main|scan_encodes\.main|scraper\.main|generate_movie_library\.main' src tests` is empty).
- **Recommendation:** Delete the module-level parsers and `__main__` guards after confirming no external caller (dead-code-archaeology), leaving cli.py as the only CLI definition, and correct the `--tmp-dir` help. Accept: `rg -n '__main__' src/tool/movies` is empty and `tool movies encode --help` describes destination-local staging.
- **Fix with:** single-source-of-truth
- **Effort:** M

### DSLP-17 · P3 · movie database location follows the code checkout

- **Area:** movies · data location
- **Where:** src/tool/movies/paths.py:4-8
- **Problem:** `PROJECT_ROOT = Path(__file__).resolve().parents[3]` puts the default database in `var/letterboxd` inside the checkout for an editable install, and inside the virtualenv's `lib/` for a wheel install (`site-packages/tool/movies/paths.py` -> `lib/python3.15/var/letterboxd`), where `rm -rf .venv` deletes it. Moving or recloning the checkout silently starts a fresh empty database (this checkout moved from ~/d/toolbox to ~/repos/toolbox and has no `var/`).
- **Recommendation:** Default to a user data directory independent of the code location (for example `~/.local/share/tool/letterboxd`), keep `MOVIES_DATA_DIR`, and print the resolved path when a new database is created. Accept: a test that the default does not depend on `__file__`, and README/docs updated.
- **Fix with:** durable-state
- **Effort:** S

### DSLP-18 · P3 · AcoustID HTTP errors print the API key

- **Area:** music · secrets
- **Where:** src/tool/music/api/acoustid.py:96-105, src/tool/music/http.py:21, src/tool/music/http.py:121
- **Problem:** The key is sent as the `client` query parameter, `HttpStatusError` embeds the full URL, and the AcoustID handler prints it. A mocked 503 printed `HTTP 503 from https://api.acoustid.org/v2/lookup?client=FAKE_SECRET&...` to stderr, so any captured log or pasted error carries the key.
- **Recommendation:** Redact credential query parameters (at least `client`) when formatting `HttpStatusError`, or send the key in the POST body. Accept: a lookup test with a fake key and a 503 asserting the key is absent from the exception text and stderr.
- **Fix with:** security
- **Effort:** S

### DSLP-21 · P3 · a TMDb API key is committed in source

- **Area:** movies · secrets
- **Where:** src/tool/movies/generate_movie_library.py:15
- **Problem:** `TMDB = "ae24...b455"` is a literal v3 API key in a tracked file, sent in query strings to api.themoviedb.org by `get_movie_metadata`. Anyone with repository read access (or any future fork or publication) gets the key, and it cannot be rotated without a commit. Other credentials in this repo (`ACOUSTID_API_KEY`) come from the environment or `vault`.
- **Recommendation:** Read the key from `TMDB_API_KEY` with the same `vault get` fallback as AcoustID (src/tool/music/api/acoustid.py:62-84), rotate the committed key at TMDb, and document the variable in README. Accept: `rg -n 'TMDB = "' src` is empty and `generate-library fetch` without the variable prints the setup hint and exits nonzero.
- **Fix with:** security
- **Effort:** S

### DSLP-22 · P3 · generate-library keeps a second movie-metadata pipeline beside the Letterboxd library

- **Area:** Needs owner · movies
- **Where:** src/tool/movies/generate_movie_library.py (507 lines), src/tool/movies/cli.py:303-310, docs/movies.md:16
- **Problem:** Walk-back candidate from the dead-code pass. `generate-library generate DIR` probes local files, fetches posters and metadata from TMDb into `movie-library-data/`, and writes a static `library.html` into the current directory; `generate-library fetch` does one title. The Letterboxd database plus `serve` and `fetch-images` already provide the browsable library, so this is a parallel metadata system with its own cache, its own HTML, a committed TMDb key (filed separately), and 10% test coverage before DSLP-4. It is live and documented, so removing it drops a user-visible command.
- **Recommendation:** Owner decides: delete `generate-library` and `generate_movie_library.py` (and the `library.html` .gitignore line) if `serve` covers the use, or keep it and fix the key ticket. Accept for deletion: `rg -n 'generate.library|generate_movie_library' src tests docs` is empty and `make test` passes.
- **Fix with:** delete
- **Effort:** S

### DSLP-23 · P3 · every command imports all movie and music modules before parsing

- **Area:** cli · startup
- **Where:** src/tool/cli.py:1-38, src/tool/movies/cli.py:1-30, src/tool/music/cli.py
- **Problem:** `tool.cli` imports both command packages eagerly, and each package's cli.py imports every implementation module (scraper, serve, encode, scan, tags, mutagen and so on) so it can register handlers. `python -X importtime -m tool --help` attributes 257 ms cumulative to `tool.cli` (`tool.music.cli` 129 ms, `tool.movies.cli` 92 ms) out of 0.46–0.55 s wall for `--help` (5 runs, 2026-11-20, macOS arm64, host load 39, so absolute numbers are noisy). Every invocation, including `--help`, `sd`, and quick `music audit` calls, pays it.
- **Recommendation:** Register subcommands with handler names and import the implementation module inside the handler (argparse `set_defaults(handler=...)` with a small lazy wrapper), keeping parser construction import-light. Accept: `python -X importtime -m tool --help` shows `tool.cli` under 50 ms cumulative on a quiet host, the parser tests and `make test` pass, and 5 interleaved paired runs of `tool --help` before and after show the ratio.
- **Fix with:** make-it-fast
- **Effort:** S

### DSLP-25 · P3 · serve binds all interfaces by default

- **Area:** Needs owner · movies
- **Where:** src/tool/movies/cli.py:313, src/tool/movies/serve.py:598-602, docs/movies-letterboxd.md
- **Problem:** `--host` defaults to `""`, so `tool movies serve` exposes the library pages and JSON APIs (`/api/movies`, `/api/search`, `/api/person`) to every host on the network, with no authentication. The docs already say so. Changing the default is a CLI contract change for anyone who opens the library from another device.
- **Recommendation:** Owner decides: default to `127.0.0.1` and keep LAN access as an explicit `--host 0.0.0.0` (recommended), or keep the current default. Accept for the change: a parser test asserting the loopback default, and docs/movies-letterboxd.md updated.
- **Fix with:** security
- **Effort:** S

### DSLP-19 · P4 · browser setup failures leak tabs and the browser

- **Area:** movies · scrape
- **Where:** src/tool/movies/scraper.py:1072-1077, src/tool/movies/scraper.py:1211-1258
- **Problem:** The crawl's cleanup `finally` starts only after the browser and every worker and discovery tab exist; if a later `new_tab()` raises, earlier tabs and the managed browser stay open and the DB connection is not closed. Read-only; not induced against a real browser.
- **Recommendation:** Acquire resources under an `AsyncExitStack` (or open the `try` before the first acquisition). Accept: a fake browser that fails on the third `new_tab()` and asserts all earlier tabs and the browser were closed.
- **Fix with:** lifecycle-concurrency
- **Effort:** S

### DSLP-20 · P4 · the browser extra builds whatever shadowdriver revision is checked out

- **Area:** build · browser extra
- **Where:** pyproject.toml:27, uv.lock:172-174, .github/workflows/ci.yml:37-41
- **Problem:** The `shadowdriver` source is a directory path (`../../d/shadowdriver/py`), so the lock pins no revision: local runs build the working tree of ~/d/shadowdriver and CI checks out its default-branch HEAD. A browser-path regression in shadowdriver lands in toolbox without a lockfile change, and the relative path only resolves from ~/repos/toolbox or a mirrored layout. repomod accepts the sibling path because shadowdriver is private and unpublished.
- **Recommendation:** Record the shadowdriver revision toolbox was last verified against (CI `ref:` on the second checkout and a line in AGENTS.md), or switch to a git source with `rev` once private git access is available. Accept: CI checks out a named shadowdriver commit.
- **Fix with:** single-source-of-truth
- **Effort:** S

### DSLP-24 · P4 · no benchmark covers the outcomes toolbox's own code decides

- **Area:** bench · coverage
- **Where:** repository (no bench target or harness); AGENTS.md `## Verification` (performance workload: none)
- **Problem:** bench-pyramid outcome audit, ranked by the risk of a missed regression: (1) CLI startup, paid by every command, unmeasured except the ad hoc importtime run in the sibling startup ticket; (2) `music audit` and `music scan` per-file overhead over a large library: the audit is pure Python and mutagen (1144 files in the owner's library per docs/music-manual-queue.md), while scan adds two ffprobe/ffmpeg passes per file whose orchestration toolbox owns; (3) `movies serve` `/api/search` latency over the shared FTS index (SQLite, query-time popularity). Encode, loudnorm, sd, scrape and tag are bound by FFmpeg, fio, network and remote rate limits, so toolbox code does not decide their time. No harness, workload, fixture or budget exists, so a regression in (1)-(3) cannot be detected or attributed; attribution would use `-X importtime` for (1), cProfile on a synthetic tagged-file corpus for (2), and SQLite `EXPLAIN QUERY PLAN` plus request timing for (3).
- **Recommendation:** Add one bench entrypoint only when a change targets these paths: start with (1) as paired `tool --help` runs and (2) as `music audit` over a generated corpus of about 1000 small tagged files (built with mutagen from silent FLAC/MP3 fixtures in tests/music/fixtures), with completed-work checks on the reported counts. Accept: a documented command that runs both with 5 interleaved samples and prints ratios against a stored baseline.
- **Fix with:** make-it-fast
- **Effort:** M

