Prefix: DSLP
Next: 26

Deslop findings are listed below. See the [roadmap](docs/roadmap.md#later) for the completed campaign and qualification follow-up.

## Tickets

### DSLP-7 · P3 · sd identifies the target by descriptive properties and cannot see remounted partitions

- **Area:** sd · lifecycle
- **Where:** src/tool/sd/__init__.py:599-622, src/tool/sd/__init__.py:680-702
- **Problem:** Each fio launch now revalidates through `same_device`, which compares descriptive properties (model, size, protocol), not a unique identity, so a same-model, same-size replacement that reuses the disk number passes. The unmounted check reads the whole-disk entry, whose `MountPoint` is "" on real diskutil (checked on this host's disk0) even while partitions are mounted, so a partition remounted after `unmountDisk` is not detected. The suite does stop after a failed workload, which bounds both windows.
- **Recommendation:** Bind the run to a stable unique identity (DiskUUID/MediaUUID or the IORegistry entry ID) once real-device evidence shows which field macOS 26 reports for SD readers, and check partition mount state via `diskutil list -plist diskN` before each launch. Test a same-property swap and a remounted partition, asserting no later fio starts.
- **Fix with:** os-boundaries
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

### DSLP-23 · P3 · every command imports all movie and music modules before parsing

- **Area:** cli · startup
- **Where:** src/tool/cli.py:1-38, src/tool/movies/cli.py:1-30, src/tool/music/cli.py
- **Problem:** `tool.cli` imports both command packages eagerly, and each package's cli.py imports every implementation module (scraper, serve, encode, scan, tags, mutagen and so on) so it can register handlers. `python -X importtime -m tool --help` attributes 257 ms cumulative to `tool.cli` (`tool.music.cli` 129 ms, `tool.movies.cli` 92 ms) out of 0.46–0.55 s wall for `--help` (5 runs, 2026-11-20, macOS arm64, host load 39, so absolute numbers are noisy). Every invocation, including `--help`, `sd`, and quick `music audit` calls, pays it.
- **Recommendation:** Register subcommands with handler names and import the implementation module inside the handler (argparse `set_defaults(handler=...)` with a small lazy wrapper), keeping parser construction import-light. Accept: `python -X importtime -m tool --help` shows `tool.cli` under 50 ms cumulative on a quiet host, the parser tests and `make test` pass, and 5 interleaved paired runs of `tool --help` before and after show the ratio.
- **Fix with:** make-it-fast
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
- **Problem:** bench-pyramid outcome audit, ranked by the risk of a missed regression: (1) CLI startup, paid by every command, unmeasured except the ad hoc importtime run in the sibling startup ticket; (2) `music audit` and `music scan` per-file overhead over a large library: the audit is pure Python and mutagen (1144 files in the owner's library per docs/roadmap.md#campaign-music-curation), while scan adds two ffprobe/ffmpeg passes per file whose orchestration toolbox owns; (3) `movies serve` `/api/search` latency over the shared FTS index (SQLite, query-time popularity). Encode, loudnorm, sd, scrape and tag are bound by FFmpeg, fio, network and remote rate limits, so toolbox code does not decide their time. No harness, workload, fixture or budget exists, so a regression in (1)-(3) cannot be detected or attributed; attribution would use `-X importtime` for (1), cProfile on a synthetic tagged-file corpus for (2), and SQLite `EXPLAIN QUERY PLAN` plus request timing for (3).
- **Recommendation:** Add one bench entrypoint only when a change targets these paths: start with (1) as paired `tool --help` runs and (2) as `music audit` over a generated corpus of about 1000 small tagged files (built with mutagen from silent FLAC/MP3 fixtures in tests/music/fixtures), with completed-work checks on the reported counts. Accept: a documented command that runs both with 5 interleaved samples and prints ratios against a stored baseline.
- **Fix with:** make-it-fast
- **Effort:** M

