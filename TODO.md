Prefix: TOOL
Next: 49

# Backlog: tool

### TOOL-41 · P3 · disk commands have never run against physical media

- **Area:** disk · qualification
- **Where:** src/tool/disk/core.py, src/tool/disk/macos.py
- **Problem:** `tool disk` is proven only against attached disk images. On real USB and SD devices these remain unverified: the cache-flush ioctl, a changed I/O Registry ID after a card swap in the same reader, `scan` continuing past real read errors, raw reads of the internal disk under sudo, and what `SolidState` and `SMARTStatus` report.
- **Recommendation:** Run `info`, `scan`, `bench` and `qualify` on a spare SD card and an external SSD. Swap an identical card during a run and confirm the next workload is refused.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** hardware: a spare SD card with reader and an external drive

### TOOL-48 · P1 · Cut over tool disk and eliminate runtime fio/Python disk closure

- **Area:** disk · integration
- **Where:** src/tool/cli.py, src/tool/disk/, tests/, .github/workflows/ci.yml, .github/tools.lock.json, README.md, docs/disk.md, build/package/install tasks
- **Problem:** Native disk migration contract in docs/roadmap.md#planned-xsh-migration.
- **Recommendation:** Integrate one native XSH dispatcher for disk; preserve `tool disk` UX, selection, output and exit 0/1/2/130; version report provenance (never claim fio ran). Retain movie Python implementation untouched; top-level dispatch must not load Python for disk. Retire Python disk source/tests only after equivalent native tests are accepted; preserve pinned oracle fixtures and opt-in differential job outside default CI/runtime. Use Buildlib, locked XSH/XSHT, fleet construction policy; remove brew/apt fio installs and runtime discovery/preflight. No fallback to old implementation on destructive errors.
- **Acceptance:** `disk-cutover` task and native CI: all disk contract/safety/workload/integrity/shred tests pass, clean install without Python or fio executes disk help/list/info/scan/bench and disposable qualification path, exec tracing proves no Python/fio descendant, docs/report consumers updated, movie regressions unchanged; record accepted exact pins. Physical destructive execution remains TOOL-41, fail closed or retain explicit unqualified opt-in for unproven native destructive platform paths until owner media proof.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** TOOL-44, TOOL-45, TOOL-46, TOOL-47
