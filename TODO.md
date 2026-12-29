Prefix: TOOL
Next: 68

# Backlog: tool

### TOOL-62 · P1 · persistent integrity v2: offset-bound nonce records, media-recovered verify-only, legacy fio read-only compat

- **Area:** disk · integrity
- **Where:** src/tool/disk_xsh/integrity.xsh, src/tool/disk_xsh/disk.xsh (qualify worker), xsh/disk/tests
- **Problem:** Reopens TOOL-46 (closed prematurely). Closure evidence was same-seed module tests. Production pattern is (seed+offset)%256 (aliased at 256-byte stride, stale/misdirected writes undetectable), verify-only generates a fresh seed instead of recovering run identity from media and opens the device writable, flush refusals are swallowed as success, and legacy fio crc32c read-only verification was never implemented.
- **Recommendation:** Versioned offset-bound records with fresh per-run nonce (32+ bytes) and deterministic payload; header committed only after confirmed flush; verify-only recovers identity from media over a read-only descriptor and works across processes/power cycles. Independently tested read-only legacy fio crc32c decoder for fio-written media; never silently accept unknown/mixed formats. First/last/non-1MiB tails, exact coverage reporting, flush unsupported vs failed distinguished.
- **Acceptance:** disk-integrity: stale/ignored/misdirected/corrupted (several offsets)/mixed run IDs/truncated/counterfeit-capacity negative controls fail; legacy fio-3.42-generated fixtures verify read-only; verify-only recovers identity from media with read-only handle in a separate process; unconfirmed flush never counts as persistence.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** TOOL-63

### TOOL-63 · P1 · resolve xsh#1816/#1817: positioned raw-fd I/O and guarded macOS device flush primitives

- **Area:** disk · stdlib
- **Where:** upstream laputa-systems/xsh (unix/fs stdlib), src/tool/disk_xsh/diskio.xsh consumers
- **Problem:** Reopens TOOL-43 in part. Toolbox still seeks+reads/writes raw descriptors (non-atomic position) and cannot confirm flush on macOS raw devices (DKIOCSYNCHRONIZECACHE unavailable), so persistence evidence on macOS is unconfirmed. Issues laputa-systems/xsh#1816 and #1817 are open.
- **Recommendation:** Smallest reusable upstream primitives: positioned read/write on raw unix descriptors; fsync-by-fd plus guarded DKIOCSYNCHRONIZECACHE flush returning typed confirmed/unsupported/failed outcomes. Address macOS uncached semantics explicitly. Pin released upstream after upstream tests; Toolbox consumes, no local workaround that fakes confirmation.
- **Acceptance:** Upstream tests pass for new primitives; Toolbox diskio uses positioned I/O and typed flush outcomes; macOS device-cache flush either confirmed via ioctl or reported unsupported (never success); disk-io task covers short I/O/EINTR/EIO and flush failure.
- **Fix with:** none
- **Effort:** M

### TOOL-64 · P1 · fio differential performance matrix incl. write/mixed workloads

- **Area:** disk · native workloads
- **Where:** src/tool/disk_xsh/workloads.xsh, xsh/disk/tests, docs/disk-xsh.md
- **Problem:** Reopens TOOL-45 in part. Closure accepted read-benchmark parity on scratch fixtures; no recorded paired differential matrix (native vs pinned fio oracle) for write and 70/30 mixed workloads with CPU/RSS and latency percentiles.
- **Recommendation:** After integrity correctness passes, run the TOOL-45 acceptance matrix: 5 paired interleaved fio/native runs per comparable workload (seq 1MiB read/write, rand 4KiB read/write, 70/30 mixed) on same direct backend; record median throughput/IOPS ratio, CPU/RSS, p50/p99/p99.9 and clock/noise policy in docs/disk-xsh.md.
- **Acceptance:** Matrix recorded with >=90% median fio throughput/IOPS per comparable workload or explicit per-workload exceptions with evidence; no speed claims from cached runs.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** TOOL-62

### TOOL-65 · P1 · destructive commands must not be presented as qualified until P0 integrity gates pass

- **Area:** disk · integration
- **Where:** docs/disk.md, docs/disk-xsh.md, AGENTS.md, disk help texts, qualify/shred verdicts
- **Problem:** Reopens TOOL-48 in part. TOOL-48 acceptance required fail-closed or explicit unqualified opt-in for unproven native destructive paths; docs and verdicts currently present qualify/shred as proven despite the integrity/flush defects above.
- **Recommendation:** Until the integrity ticket acceptance passes, label native destructive paths unqualified in docs/help/verdicts and require the existing explicit confirmation flow without implying media qualification. Restore qualified presentation only with recorded gate evidence.
- **Acceptance:** Docs/help/verdict text carries unqualified status; no qualified claim remains without evidence; recorded evidence flips wording when gates pass.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** TOOL-62

### TOOL-66 · P1 · shred/ATA flush semantics: typed outcomes, no swallowed refusals

- **Area:** disk · destructive orchestration
- **Where:** src/tool/disk_xsh/shred.xsh, src/tool/disk_xsh/diskio.xsh, xsh/disk/tests
- **Problem:** Reopens TOOL-47 in part. diskio.flush_tolerate converts ENOTTY/EINVAL/EOPNOTSUPP on /dev/* into success, so shred write phases can report completion with unconfirmed persistence; verdict wording distinguishes errors but not unconfirmed flush.
- **Recommendation:** Route all flushes through typed Confirmed/Unsupported/Failed outcomes; shred results and verdicts distinguish confirmed persistence from unconfirmed; unsupported flush on a destructive path surfaces as its own failure class, never success.
- **Acceptance:** disk-shred task: flush confirmed/unsupported/failed cases report distinctly; verdict never claims completed persistence on unsupported flush; existing region/ATA controls unchanged.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** TOOL-63

### TOOL-67 · P2 · launcher dispatch and Makefile orchestration into XSH/Buildlib; shell only for runtime bootstrap; prune CI Python/uv

- **Area:** python-exit · build
- **Where:** packaging/scripts/tool, Makefile, scripts/tasks.xsh, .github/workflows, pyproject.toml
- **Problem:** Reopens TOOL-61 in part. Dispatch logic and Makefile lint/test orchestration still live in POSIX shell; CI still provisions CPython/uv for ordinary checks that no longer need Python.
- **Recommendation:** Minimal sh bootstrap acquires the pinned runtime and execs an XSH dispatcher (frozen help + routing + errors in XSH). Makefile lint/test become thin Buildlib catalog invocations (scripts/tasks.xsh) with orchestration in XSH. Remove CPython/uv provisioning from CI jobs that only run native checks; keep uv only where building the wheel is the job.
- **Acceptance:** Fresh venv wheel install still runs tool with no Python involved; make lint/test pass via Buildlib tasks; CI ordinary jobs run without Python provisioning; Linux FFmpeg failure resolved without weakening acceptance (separate evidence).
- **Fix with:** none
- **Effort:** M

### TOOL-41 · P3 · disk commands have never run against physical media

- **Area:** disk · qualification
- **Where:** xsh/disk (native entry), docs/disk-xsh.md hardware gate
- **Problem:** `tool disk` ran on a spare SD card during TOOL-48 (list/info byte-identical, full qualify PASS, verify-only PASS, naive shred). Still unverified on real media: an external SSD/USB drive, a card swap mid-run changing attachment identity, scan continuing past real read errors, and SMART reporting through a USB bridge.
- **Recommendation:** Run `info`, `scan`, `bench` and `qualify` on a spare SD card and an external SSD. Swap an identical card during a run and confirm the next workload is refused.
- **Acceptance:** info/scan/bench/qualify PASS on a spare external SSD; mid-run card swap refused at next workload; results recorded in docs/disk-xsh.md hardware gate.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** hardware: a spare SD card with reader and an external drive

