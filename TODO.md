Prefix: TOOL
Next: 62

# Backlog: tool

### TOOL-41 · P3 · disk commands have never run against physical media

- **Area:** disk · qualification
- **Where:** xsh/disk (native entry), docs/disk-xsh.md hardware gate
- **Problem:** `tool disk` ran on a spare SD card during TOOL-48 (list/info byte-identical, full qualify PASS, verify-only PASS, naive shred). Still unverified on real media: an external SSD/USB drive, a card swap mid-run changing attachment identity, scan continuing past real read errors, and SMART reporting through a USB bridge.
- **Recommendation:** Run `info`, `scan`, `bench` and `qualify` on a spare SD card and an external SSD. Swap an identical card during a run and confirm the next workload is refused.
- **Acceptance:** info/scan/bench/qualify PASS on a spare external SSD; mid-run card swap refused at next workload; results recorded in docs/disk-xsh.md hardware gate.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** hardware: a spare SD card with reader and an external drive

### TOOL-49 · P3 · port disk contract checker to XSH

- **Area:** python-exit
- **Where:** xsh/disk/fixtures/check.py, scripts/disk_checks.xsh
- **Problem:** check.py is the last Python file in the disk-contract path; CI disk checks still need a Python interpreter for it despite the native gate.
- **Recommendation:** Port check.py to check.xsh (manifest entry/parse cases + frozen help drift via captured subprocess output) and invoke it from disk_checks.xsh with the pinned XSH runtime; delete check.py.
- **Acceptance:** make disk-contract passes with no Python involved; output PASS/FAIL lines unchanged.
- **Fix with:** none
- **Effort:** S

### TOOL-51 · P3 · route top-level help through the XSH entry

- **Area:** python-exit
- **Where:** src/tool/cli.py, src/tool/help.py
- **Problem:** tool --help still needs the argparse disk registration in cli.py solely to render the disk sections; three CLI schemas exist (argparse, entry FlagSpec, frozen helptexts).
- **Recommendation:** Serve bare/-h/--help for tool and tool disk from frozen help texts in the XSH entry (HELP_TOP), delete configure_disk_parser and help.py, keep movies argparse registration until movies port.
- **Acceptance:** printf '' | tool --help byte-identical to frozen tool.txt; make disk-contract and test_cli pass.
- **Fix with:** none
- **Effort:** M

### TOOL-52 · P3 · port movies ffprobe parsing to XSH

- **Area:** python-exit
- **Where:** src/tool/movies/probe.py
- **Problem:** probe.py is the ffprobe JSON parsing base for scan/encode/prepare; Python implementation blocks every movies slice.
- **Recommendation:** Port to src/tool/movies_xsh/probe.xsh with typed records; port probe tests to native xsht tests; Python probe stays until consumers port.
- **Acceptance:** Native probe tests pass against recorded ffprobe fixtures; records match Python dataclass fields.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** TOOL-51

### TOOL-53 · P3 · port movies scan-encodes to XSH

- **Area:** python-exit
- **Where:** src/tool/movies/scan_encodes.py, src/tool/movies/cli.py
- **Problem:** scan-encodes is a read-only directory scan built on probe parsing; still Python-dispatched.
- **Recommendation:** Port scan-encodes as an XSH entry subcommand under a movies entry; route dispatch in cli.py for ported subcommands; delete Python module + tests.
- **Acceptance:** Native tests + CLI parity (help/errors) pass; make test shrinks accordingly.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-52

### TOOL-54 · P3 · port movies merge-srt to XSH

- **Area:** python-exit
- **Where:** src/tool/movies/merge_srt.py
- **Problem:** merge-srt does SRT parse/merge/retime work in Python; self-contained text processing.
- **Recommendation:** Port to XSH entry subcommand with native tests; fixture SRTs cover retiming and overlap recording.
- **Acceptance:** Native merge-srt tests pass; golden outputs match Python fixtures.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-51

### TOOL-55 · P3 · port movies crop detection to XSH

- **Area:** python-exit
- **Where:** src/tool/movies/crop.py
- **Problem:** cropdetect parsing and crop argument computation are Python; small self-contained slice.
- **Recommendation:** Port cropdetect parse + argument computation to XSH with native tests over recorded ffmpeg output.
- **Acceptance:** Native crop tests pass; arguments match Python for fixture streams.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** TOOL-52

### TOOL-56 · P3 · port movies mkvtomp4 and publish helpers to XSH

- **Area:** python-exit
- **Where:** src/tool/movies/mkvtomp4.py, src/tool/movies/publish.py
- **Problem:** Remux publication (atomic no-overwrite publish) is Python; publish helpers are reused by encode paths.
- **Recommendation:** Port publish + mkvtomp4 to XSH entry subcommand; native tests cover publication contract and dry-run default.
- **Acceptance:** Native tests pass; output messages match Python contract fixtures.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-51

### TOOL-57 · P3 · port movies loudnorm to XSH

- **Area:** python-exit
- **Where:** src/tool/movies/loudnorm.py
- **Problem:** Two-pass loudnorm measurement/normalize loop is Python ffmpeg orchestration.
- **Recommendation:** Port to XSH entry subcommand; native tests with recorded loudnorm JSON.
- **Acceptance:** Native tests pass; measured values match Python on fixtures.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-52

### TOOL-58 · P3 · port movies generate-library to XSH

- **Area:** python-exit
- **Where:** src/tool/movies/generate_movie_library.py
- **Problem:** Library HTML generation walks directories and renders templates in Python.
- **Recommendation:** Port walk + rendering to XSH entry subcommand; golden HTML fixtures.
- **Acceptance:** Native tests pass; generated HTML matches Python golden output.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-51

### TOOL-59 · P3 · port movies prepare to XSH

- **Area:** python-exit
- **Where:** src/tool/movies/prepare.py
- **Problem:** prepare orchestrates SRT matching/embedding and shrink-or-copy decisions in Python.
- **Recommendation:** Port after probe/publish primitives land; native tests ported from test_prepare.
- **Acceptance:** Native tests pass; shrink-or-copy decisions match Python fixtures.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-56

### TOOL-60 · P3 · port movies encode core to XSH

- **Area:** python-exit
- **Where:** src/tool/movies/encode.py, src/tool/movies/verified_movie.py, src/tool/movies/movie_quality.py
- **Problem:** The measured encode search (optimize/convert/legacy encode) is the largest Python component and blocks Python exit.
- **Recommendation:** Port probe-driven measured search, holdout fidelity and publication to XSH after probe/publish/prepare slices; port verified/encoding tests.
- **Acceptance:** Native verified-movie tests pass; optimize/convert gates behave identically on fixtures.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** TOOL-59

### TOOL-61 · P3 · retire Python packaging and test runner

- **Area:** python-exit
- **Where:** pyproject.toml, src/tool/cli.py, Makefile
- **Problem:** After all commands port, Python remains only as launcher and test runner; uv_build wheel entry point is a Python script.
- **Recommendation:** Make the tool entry an XSH-runtime bootstrap (shell or vendored pattern proven in wheel smoke), replace make test with native suites + contract fixtures, delete src/tool Python package.
- **Acceptance:** Fresh venv install runs tool disk/movies with no Python interpreter involved; make test-lint equivalents pass.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** TOOL-60

### TOOL-50 · P4 · port CLI startup benchmark to XSH

- **Area:** python-exit
- **Where:** bench/cli_startup.py, tests/test_bench_cli_startup.py
- **Problem:** The startup benchmark is Python; it also predates the shim and should measure shim + runtime dispatch.
- **Recommendation:** Port bench/cli_startup.py to bench/cli_startup.xsh with a native xsht test for its checks; delete both Python files.
- **Acceptance:** make bench-check (new) passes; benchmark output format unchanged.
- **Fix with:** none
- **Effort:** S

