# Roadmap

This document records design and acceptance contracts. The existing [TODO tracker](../work/tickets) owns concrete work and dependency ordering; do not duplicate it in a mutable Sequence. The owner activated the disk-first XSH migration on 2026-12-29. Resume from ready TOOL-42–48 records, using the existing tracker until the fleet's checked structured-ticket cutover.

The music commands and their curation campaign left this repository in `1d6ed2e`. Read the old plan with `git show 1d6ed2e^:docs/roadmap.md`.

The verified Apple-native movie workflow is described in [movies-encoding.md](movies-encoding.md). Qualifying its initial fidelity thresholds and the 2× wall-time target across a representative library (grain, animation, darkness, fast motion, HDR, and previously compressed inputs) remains open.

## Planned: self-contained disk health and recovery

`disk info` now reads ATA SMART pass/fail status through built-in Linux ATA
pass-through. It does not yet report SMART attributes or logs, and it does not
cover NVMe or bridges that block pass-through. Add protocol reads for supported
ATA, SAT and NVMe devices, including attributes and logs where the bridge exposes
them. Keep unsupported or hidden SMART data explicitly unavailable.

Add a read-only partition and filesystem recovery scan that reports located
signatures, candidate boundaries and coverage without modifying the disk. Include
LUKS markers and ext-family backup superblocks, and distinguish a missing partition
map from an empty disk. Do not make partition-table repair or file extraction part
of a read-only scan.

`disk shred` defaults to partial random overwrites. `--ata` uses ATA Enhanced Security Erase on supported Linux ATA/SAT devices;
`--overwrite` remains a slower host zero pass plus full read-back verification.
Multi-pass and cryptographic erase modes are CLI stubs. Expand protocol-aware
device sanitize support while keeping host-addressable overwrite distinct from
purge-level sanitization, especially for flash media with remapped cells.

## Planned: XSH migration

**Disk-first campaign (owner-authorized 2026-12-29).** Retire the complete Python disk command family and production fio dependency. The existing TODO graph TOOL-42–48 is authoritative; TOOL-41 remains the separate physical-media gate. Other first-party Python commands remain future work; movie encoding and the shelved music consumer are not part of this campaign.

### Contract

- Library first: typed positioned I/O, buffer alignment, bounded transfer/extent traversal, cancellation, timing, CRC32C and useful statistics belong in XSH stdlib when generalizable; Toolbox owns disk policy and CLI. Reuse existing XSH primitives, upstream the smallest missing host capabilities with tests and consume released pins. No new repository, arbitrary syscall/ioctl escape hatch, workload-specific Rust intrinsic, Python sidecar or new runtime dependency.
- fio is a differential oracle only: tag fio-3.42, peeled commit [ab77643023f5d7e3c1b71a7576a564f368bf577a](https://github.com/axboe/fio/commit/ab77643023f5d7e3c1b71a7576a564f368bf577a). Reimplement the admitted behavior from contracts and measured fixtures, do not copy GPL code or build a generic fio clone. Current engine is psync, direct=1, iodepth=1; no asynchronous engines, distributed I/O or job-file compatibility. Retain existing fio verification media support read-only with pinned-format fixtures; new writes use a versioned format, never masquerade as fio.
- Preserve [disk safety and command contracts](disk.md): external/removable whole-device mutation only, root backing and mount exclusion, exact confirmations, attachment identity, fail-closed evidence, privilege boundary, cleanup and honest integrity coverage. Verify-only uses read-only handles. Keep live device effects outside unattended testing, including ATA recovery and all physical destructive tests; no actual disk action authorized by campaign planning.
- Native platform targets: Linux musl amd64/arm64, macOS arm64 (existing macOS 26+ minimum; qualify current supported target). Use regular files, isolated Linux loop/VM fixtures and macOS attached images with explicitly injected test authorization; no production eligibility bypass. Run disjoint platform and engine lanes after the first contract slice; serialize shared interfaces, integration and release.
- Correctness before performance: retain byte/error/coverage semantics and report contract; explicitly identify engine and format revision, never fabricate fio provenance. For matched QD1 direct workloads require paired measurements against pinned fio on identical hardware, 90% median throughput/IOPS target with repeat/noise controls; characterize CPU/RSS/latencies and interpreted vs incremental AOT. Never trade integrity or cancellation for performance.

### Baseline and verification boundary

Inspected Toolbox [0b994b5d218b2450bc8394c3330f4d8274cf3c16](https://github.com/joshuarli/toolbox/commit/0b994b5d218b2450bc8394c3330f4d8274cf3c16). `src/tool/disk/core.py` owns the workload/safety/JSON orchestration, `linux.py` and `macos.py` backend operations, `ata.py` and `shred_worker.py` specialized destructive paths; `preflight.py` locates fio >=3.42. Existing macOS image tests cover complete/tail verification and multiple corrupt blocks; physical hardware is explicitly unqualified (TOOL-41). TOOL-42 froze the contract: pinned XSH/XSHT `12ec751eb459b63b7dc98f3336f4f07507a530ba`, Buildlib `e8fc4e6f1d9f1e1f34ced0924faf5b3fbd363660`, fio oracle `ab77643023f5d7e3c1b71a7576a564f368bf577a`; 160 focused disk tests pass in about 3.2 s and the `disk-contract` Buildlib task reproduces list/info fixtures through the XSH entry. Details and the TOOL-43 capability inventory are in [disk-xsh.md](disk-xsh.md).

The hardware gate is independent of local implementation progress. Before normal destructive native use on an unqualified platform, require owner-authorized expendable physical media and an explicit acceptance receipt; do not weaken normal production device checks or automatically fall back to Python/fio. Report hardware gaps separately from image/fixture evidence.

## Planned: Universal music metadata catalog consumer (owner-triggered)

**State: planned, not active (2026-12-18); outside the current fleet
concentration.** Do not start through normal fleet work or displace the
existing XSH migration or movie work.

The [Extensions music catalog roadmap](https://github.com/joshuarli/extensions/blob/main/docs/roadmap.md)
owns bulk acquisition, provenance, reconciliation and a versioned local
SQLite/FTS5 catalog under `$DL_ROOT/music` (overrideable). This mirrors the
Letterboxd archive/consumer split. Toolbox is a coordination point, not a
second catalog ingester or database owner.

Music commands were deliberately transplanted out of Toolbox in `1d6ed2e`.
Preserve that decision: at activation identify the actual current music CLI
owner, inspect its contracts and transfer the following consumer scope to
its roadmap before implementation; do not resurrect removed commands or
silently introduce a new repository. If ownership cannot be established,
record the blocker and seek owner direction.

- C0: Agree with Extensions M0 on a versioned read-only catalog contract,
  stable IDs, source provenance, ambiguity/confidence, path discovery and
  a small offline fixture. Consumer work can proceed against the fixture in
  parallel with imports; do not bind to internal staging tables.
- C1: In the music-command owner, support local search, recording/edition
  identification, discographies, versions, tag suggestions and release-ID
  artwork references; preserve exact-edition vs release-group distinction,
  existing dry-run/no-write and opt-in mutation behavior. Keep external
  lookups optional, authorized and explicit; no network required for local
  catalog search. Acoustic identification must distinguish local fingerprint
  matching from lookup-only metadata/AcoustID mappings.
- C2: Qualify against the published catalog after Extensions M2, including
  ambiguity, absent/stale catalog, schema incompatibility, missing records,
  snapshot replacement during reads, Unicode, classical, cover/remaster
  and compilation cases. Benchmark local latency and identification/tagging
  accuracy against a representative owner-approved library without retaining
  personal data in fixtures. Never silently downgrade confidence or guess tags.
- C3: Consider common media catalog conventions with the existing Letterboxd
  movie consumer only after real overlap is demonstrated; avoid a generic
  media framework and keep databases independent.

No bulk audio acquisition, new service, automatic artwork prefetch, change
to destructive defaults or scope expansion into the active fleet campaign.
