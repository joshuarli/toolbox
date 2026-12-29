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

### TOOL-42 · P1 · Freeze disk contract and qualify the first read-only XSH slice

- **Area:** disk · baseline
- **Where:** src/tool/disk/, tests/test_disk*.py, tests/test_preflight.py, tests/test_macos.py, tests/test_cli.py
- **Problem:** Native disk migration contract in docs/roadmap.md#planned-xsh-migration.
- **Recommendation:** Capture exact Python CLI/JSON/exit/refusal fixtures and fio 3.42 workloads, pin the released XSH/XSHT pair and oracle commit ab77643023f5d7e3c1b71a7576a564f368bf577a. Run baseline disk tests and time focused checks; reproduce one list/info fixture through real XSH entry. Add a native Buildlib task and narrow test target for subsequent slices; no new tracker.
- **Acceptance:** Existing focused Python tests and new `disk-contract` Buildlib task pass; compare stdout/stderr/exit and JSON with nondeterminism normalized; zero writes, no privileged real-device tests; record exact revisions and measured timings.
- **Fix with:** none
- **Effort:** S

### TOOL-43 · P1 · Qualify reusable XSH positioned and direct I/O primitives

- **Area:** disk · stdlib
- **Where:** XSH released API, new Toolbox I/O fixture tests
- **Problem:** Native disk migration contract in docs/roadmap.md#planned-xsh-migration.
- **Recommendation:** Reuse XSH fd/bytes/fs/time/random/guarded ioctl APIs. Demonstrate exact missing capabilities before requesting smallest upstream XSH additions (aligned reusable buffer, positioned read/write, uncached platform options, error/short transfer, flush, monotonic timing, CRC32C). No unsafe arbitrary ioctl or whole workload intrinsic; XSH owns algorithms. Pin releases after upstream tests; no Python/C helper or fio fallback.
- **Acceptance:** `disk-io` task: regular-file and native disposable block fixtures, 512/4096 alignment, offsets/tails, EOF, short I/O, EINTR/EIO/ENOSPC, cancellation, flush failure, descriptor cleanup and strict read-only handle; no silent buffered fallback. Test Linux musl amd64/arm64 and macOS arm64.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-42

### TOOL-44 · P1 · Port disk inventory and attachment-bound safety

- **Area:** disk · platform
- **Where:** src/tool/disk/{linux,macos,ata,core}.py, tests/test_disk_linux.py, tests/test_macos.py, tests/test_disk_ata.py
- **Problem:** Native disk migration contract in docs/roadmap.md#planned-xsh-migration.
- **Recommendation:** Port typed geometry/identity/SMART, whole disk selection, partition and root backing proof, mount/holder checks, privilege boundaries, automount inhibition and exact confirmations. Preserve Linux sysfs/mountinfo/diskseq and macOS diskutil plist/I/O Registry identity. Bind opened descriptor identity to authorized target and revalidate around mutation; fail closed on missing or changed evidence. Use existing platform utilities only where native replacement is not yet proven.
- **Acceptance:** `disk-safety` task: parity with Python fixture/refusal suite; negative controls for mounted/root/internal/virtual/partition, hot-swap, APFS backing, symlink/device alias, permission/unknown geometry, multi-target validation and marker cleanup; zero write calls on rejection.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-42

### TOOL-45 · P1 · Implement typed XSH fio-subset workload engine

- **Area:** disk · native workloads
- **Where:** src/tool/disk/core.py (FioTest, benchmarks, extent planning, run_test), new native workload module
- **Problem:** Native disk migration contract in docs/roadmap.md#planned-xsh-migration.
- **Recommendation:** Implement synchronous depth-one positioned I/O; 1 MiB sequential and 4 KiB random read/write, 70/30 mixed, direct/no-cache semantics, time-based ramp excluded from measurements, seeded aligned random offsets with replacement, finite extents, cancellation, progress, separate read/write counters/latency distributions. Share pure reusable routines upstream where justified, no fio CLI/job parser. Use pinned fio only on scratch fixtures as oracle.
- **Acceptance:** `disk-workloads` task: deterministic fake-clock/offset tests, exact bytes/operation/error counts, bounds and no writes in scan/bench, real scratch-file and image/loop tests; 5 paired interleaved fio/native runs for each comparable workload after correctness, median >=90% fio throughput/IOPS on same direct backend, report CPU/RSS and p50/p99/p99.9 with noise/clock policy; no speed claims from caches.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** TOOL-43

### TOOL-46 · P1 · Port full and sampled qualification with persistent verification

- **Area:** disk · integrity
- **Where:** src/tool/disk/core.py (integrity_tests, verify_only_tests, full_capacity_extents, sampled_extents), tests/test_disk_image.py
- **Problem:** Native disk migration contract in docs/roadmap.md#planned-xsh-migration.
- **Recommendation:** Use versioned offset-bound CRC32C records with fresh per-run nonce and deterministic payload; require current run identity on immediate verification, allow verify-only for a consistent previous run after power cycle. Preserve existing fio-written media read-only verification via independently tested legacy decoder for admitted fio layouts; never silently accept unknown/mixed formats. Verify first/last and non-1MiB tails; fix sampled last-region alignment gap and report actual coverage; preserve old sampled geometry for legacy verify. Distinguish read/write verification, errors, incomplete coverage, flush unsupported/failure and no report on cancel.
- **Acceptance:** `disk-integrity` task: full/tail and sampled fixtures, 512/4096 sectors, stale/ignored/misdirected writes, corruption at several offsets, mixed run IDs, truncated data, read-only legacy fio fixtures and interrupted writes fail as appropriate; full scan counts each failure; report exact verified coverage; native image reattach verify succeeds.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** TOOL-43, TOOL-45

### TOOL-47 · P1 · Port shred and ATA erase/recovery without widening authority

- **Area:** disk · destructive orchestration
- **Where:** src/tool/disk/{shred_worker,ata,core}.py, tests/test_disk_shred.py, tests/test_disk_ata.py
- **Problem:** Native disk migration contract in docs/roadmap.md#planned-xsh-migration.
- **Recommendation:** Port existing partial random overwrite, zero-and-read-back, ATA capability/status/temporary-password recovery and refusal-only stubs; use same safety gate as qualification. Preserve bounded write regions, cache flush semantics, warning that partial writes are recoverable, and distinction between host overwrite and purge. Keep ATA protocol effect narrow and test through fake transport; no real firmware commands in CI.
- **Acceptance:** `disk-shred` task: exact region/byte bounds and confirmations, zero overwrite/read-back, failure/cancel/flush reporting, ATA encoded request/status/recovery controls and no unsafe command on unsupported bridge, unknown state or rejected target; test only scratch artifacts.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-43, TOOL-44

### TOOL-48 · P1 · Cut over tool disk and eliminate runtime fio/Python disk closure

- **Area:** disk · integration
- **Where:** src/tool/cli.py, src/tool/disk/, tests/, .github/workflows/ci.yml, .github/tools.lock.json, README.md, docs/disk.md, build/package/install tasks
- **Problem:** Native disk migration contract in docs/roadmap.md#planned-xsh-migration.
- **Recommendation:** Integrate one native XSH dispatcher for disk; preserve `tool disk` UX, selection, output and exit 0/1/2/130; version report provenance (never claim fio ran). Retain movie Python implementation untouched; top-level dispatch must not load Python for disk. Retire Python disk source/tests only after equivalent native tests are accepted; preserve pinned oracle fixtures and opt-in differential job outside default CI/runtime. Use Buildlib, locked XSH/XSHT, fleet construction policy; remove brew/apt fio installs and runtime discovery/preflight. No fallback to old implementation on destructive errors.
- **Acceptance:** `disk-cutover` task and native CI: all disk contract/safety/workload/integrity/shred tests pass, clean install without Python or fio executes disk help/list/info/scan/bench and disposable qualification path, exec tracing proves no Python/fio descendant, docs/report consumers updated, movie regressions unchanged; record accepted exact pins. Physical destructive execution remains TOOL-41, fail closed or retain explicit unqualified opt-in for unproven native destructive platform paths until owner media proof.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** TOOL-44, TOOL-45, TOOL-46, TOOL-47
