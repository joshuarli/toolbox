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

### TOOL-61 · P3 · retire Python packaging and test runner

- **Area:** python-exit
- **Where:** pyproject.toml, src/tool/cli.py, Makefile
- **Problem:** After all commands port, Python remains only as launcher and test runner; uv_build wheel entry point is a Python script.
- **Recommendation:** Make the tool entry an XSH-runtime bootstrap (shell or vendored pattern proven in wheel smoke), replace make test with native suites + contract fixtures, delete src/tool Python package.
- **Acceptance:** Fresh venv install runs tool disk/movies with no Python interpreter involved; make test-lint equivalents pass.
- **Fix with:** none
- **Effort:** L

