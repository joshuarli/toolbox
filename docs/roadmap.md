# Roadmap

This is the single plan for this repository. No campaign is active; open work is in [TODO.md](../TODO.md).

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

Move first-party Toolbox commands from Python to XSH, one command family at a time.
Start with portable, read-only CLI parsing, inventory, or planning against recorded
fixtures; match exit status, stdout/stderr, paths, and no-write behavior before switching
an entry point. Keep FFmpeg, Swift helpers and browser dependencies behind their existing
interfaces unless a separate change is justified. Preserve the current media fidelity and
encoding policy during the port.

Defer disk qualification/erase and Apple-native movie implementation and proof until the
owner's Mac is connected. Linux fixtures cannot qualify a real disk, VideoToolbox, or
destructive behavior. Compare with the Python command until each replacement is qualified;
then remove retired Python entry points and dependencies only after their last callers
are migrated. Do not change current defaults as part of planning.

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
