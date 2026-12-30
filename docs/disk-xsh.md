# Disk XSH migration contract

Frozen baseline for the disk-first XSH campaign (TOOL-42–48 in `work/tickets/`).
The Python implementation in `src/tool/disk/` stays the reference until
TOOL-48 cutover; nothing here changes its behavior.

## Pins

| Component | Pin |
|---|---|
| XSH runtime + `xsht` checker | release `12ec751eb459b63b7dc98f3336f4f07507a530ba` (same source revision for both; `bootstrap/xsh-runtime.lock`, `bootstrap/xsht-runtime.lock`) |
| Buildlib XSH library | release `e8fc4e6f1d9f1e1f34ced0924faf5b3fbd363660` (`bootstrap/buildlib-tasks.lock`, paired with the runtime pin by `usr` `xsh-library.lock`) |
| fio differential oracle | tag `fio-3.42`, peeled commit `ab77643023f5d7e3c1b71a7576a564f368bf577a` |

Run the gate with `make disk-contract` or
`bootstrap/buildlib-tasks scripts/tasks.xsh run disk-contract`.
The make target acquires the pinned pair through `bootstrap/xsh-products`,
type-checks the XSH sources, runs the native tests, then runs the
differential fixture check. No device access and no writes outside
`.work/tmp` are involved.

## Frozen fixtures

`xsh/disk/fixtures/manifest.json` (regenerate with
`xsh/disk/fixtures/generate.py`, verify with `xsh/disk/fixtures/check.py`):

- `info`/`list` stdout, stderr and exit for macOS and Linux descriptions,
  including the live `disk4` SD card description captured 2026-12-29.
  The XSH entry (`xsh/disk/disk.xsh --fixture`) reproduces these exactly;
  refusals cover partitions on all naming schemes, raw `/dev/r` paths,
  invalid and duplicate identifiers, and non-physical disks (all exit 2
  with the Python `ERROR:` messages).
- fio argv for every admitted workload (sequential/random/mixed benches,
  full scan with tail, full and sampled integrity with a fixed seed,
  verify-only) plus sampled extent geometry. Frozen only in TOOL-42;
  the native workload engine (TOOL-45) is checked against the same cases.
- JSON report shape (keys, command string, versions; `finished_at` is the
  only normalized field). Help text for `tool` and every `disk` subcommand
  is frozen verbatim as a drift guard until cutover.

Baseline timings on this host (macOS arm64, 2026-12-29): the seven focused
disk test files pass 160 tests in about 3.2 s serially; `make disk-contract`
takes about 1 s warm once the pinned pair is cached.

## XSH capability inventory (input to TOOL-43)

Probed against the pinned `xsht api`; nothing here was assumed.

- `fs.open_file` returns an `FsFile` with positioned `read_at`/`write_at`
  (EINTR retried, short reads at EOF, errno preserved), `sync`, `size` and
  `identity` — but regular files only; block devices fail. Raw devices
  must go through `unix.open_fd`, which supports a `direct` flag whose
  reads/writes the runtime moves through an aligned buffer.
- No positioned read/write exists on a raw descriptor: random access is
  `unix.seek_fd` plus `unix.read_fd`/`unix.write_fd` (short counts
  returned to the caller). That is sound for the synchronous depth-one
  engine but is a candidate for one small upstream addition.
- `hash.crc32c`, `time.monotonic`, `random.bytes`/`secure_bytes` and
  `fs.fsync` (path-based, `.Full`/`.Barrier`) exist. Linux also has
  `linux.blockdev_flush`, `linux.block_devices` and the `linux.ata_*`
  family, with `test.linux_fake` storage fixtures for native tests.
  There is no macOS module and no block-device ioctl in the guarded
  `linux.ioctl`; macOS cache flush (`DKIOCSYNCHRONIZECACHE`) needs either
  a subprocess today or a future guarded addition.

## TOOL-43 qualification

`xsh/disk/diskio.xsh` wraps the primitives above: owned regular files,
raw descriptors with an optional direct flag, pre-host alignment checks
(512/4096), chunked short-transfer loops, monotonic deadlines, flush
dispatch by descriptor kind, and identity/size from the open handle.
`make disk-io` runs its native tests. Results on 2026-12-29: 13/13 pass
on macOS arm64 (host), Linux musl arm64 and Linux musl amd64 (Debian
trixie containers, pinned binaries verified against the locks).
Qualification caught two defects already fixed: a past deadline near the
monotonic origin collided with the no-deadline sentinel, and Linux
`blockdev_flush` rejects regular files, so flush now dispatches on
descriptor kind. EOF short reads, read-only refusal, close cleanup,
seek/flush refusals on `/dev/null`, and `/dev/full` write failures
surface as errors; EINTR is retried by the runtime contracts. Real
block-device transfers still need a privileged run (TOOL-41 hardware):
unprivileged opens of `/dev/rdisk4` fail with EACCES on macOS.

Two smallest upstream additions are requested with probe evidence:
positioned read/write on raw descriptors
([xsh#1816](https://github.com/laputa-systems/xsh/issues/1816)) and
descriptor flush including guarded `DKIOCSYNCHRONIZECACHE`
([xsh#1817](https://github.com/laputa-systems/xsh/issues/1817)).
Until they land, seek+loop and path-based flush dispatch are the
documented Toolbox-side behavior, with no silent buffered fallback.

## TOOL-44 inventory and safety

`xsh/disk/safety.xsh` holds attachment identity comparison, mounted
volume proof from decoded disk lists (including APFS stores, fail-closed
on unreadable evidence), physical-list parsing and the unmounted check.
`xsh/disk/macos.xsh` ports diskutil/ioreg plist parsing (root backing,
registry IDs, partition ranges) with live commands converting plist
output through `plutil`. `xsh/disk/disk_linux.xsh` reads sysfs geometry,
USB link details, mounts and `diskseq` attachment IDs, creates the
automount inhibit marker, and reads ATA SMART status through the guarded
`linux.ata_smart_status` call. The entry dispatches live `list`/`info`
by platform with the macOS 26+ gate; fixture mode remains for tests.

Verified 2026-12-29: `make disk-safety` (29 native tests, Python parity
cases for refusals, APFS backing, hot-swap identity and fake sysfs) and
live `list`/`info` output byte-identical to Python on the real `disk4`
SD card. Linux runs pass in the arm64 container, including the inhibit
marker lifecycle as root. Zero write calls occur on any refusal path in
the native tests (alignment/refusal checks precede host I/O).

## TOOL-45 workload engine

`xsh/disk/workloads.xsh` executes the admitted fio subset synchronously
at depth one: time-based benches with the Python ramp rule, finite
extent scans, seeded Park-Miller random and 70/30 mixed offsets,
per-direction byte/operation/error counts, nearest-rank p50/p99/p99.9
latencies and deadline cancellation. Builders reproduce the frozen
workload names, block sizes and extent geometry (full-device tail and
twenty sampled regions); `make disk-workloads` runs 37 native tests
including exact finite-scan byte counts on scratch files.

Paired comparison (2026-12-29, Linux arm64 container, 256 MiB scratch
file, direct I/O both sides, oracle fio 3.42 built at `ab77643…`):
seven interleaved 5 s pairs per workload. Median native/fio throughput
ratio 1.00 for sequential 1 MiB reads and 1.12 for random 4 KiB reads,
both above the 0.90 gate; host variance between runs is large, so treat
the medians as the evidence, not any single pair. macOS has no direct
open flag in the pinned runtime (`direct` is rejected there), so the
macOS comparison stays buffered-only until an upstream addition; Linux
direct is the qualified path.

One frozen-oracle divergence found: Python `FioTest.argv` passes
`--memory=normal`, which fio 3.42 rejects as an unrecognized option.
The comparison drops that one flag; TOOL-48 removes the Python argv
with the rest of the fio closure.

## TOOL-46 integrity execution

`xsh/disk/integrity.xsh` writes deterministic CRC32C-bound payloads
(byte pattern from seed and absolute offset, matching the Python
pattern), flushes, then reads back and compares block by block;
verify-only regenerates expectations from the seed. Mismatches count
and continue with the first offset recorded; I/O errors abort the
extent; cancellation and flush failure surface as distinct failures.
The sampled-extent planner now extends the last region to the exact
end of the device instead of aligning it down and leaving a trailing
gap. `make disk-integrity` runs the suite: CRC parity vectors computed
with an independent Python Castagnoli implementation, full write and
verify on scratch files, three-block corruption detection with exact
first offset, sampled regions on a sparse 2 GiB file, cancellation and
flush failure. 44 native tests pass on macOS arm64.

## TOOL-47 shred and ATA erase

`xsh/disk/shred.xsh` ports naive range planning (disk and partition
edges plus seeded scattered spans, merged and disjoint), verified zero
overwrite with flush-then-read-back, and the ATA Enhanced Security
Erase sequence with password compensation and recovery, mirroring the
Python worker's messages and ordering. ATA commands go through the
guarded `linux.sg_io_command` pass-through with CDBs built here;
identity parsing, register decoding and validation are pure and tested
against the Python vectors. Execution revalidates attachment identity
and erasability before and during destructive passes, and unmounted
proof gates raw access. `make disk-shred` runs 51 native tests
including scratch-file naive and overwrite executions.

Not yet hardware-proven: no ATA device is attached in this environment
(the SD reader is not an ATA device), so erase/recovery sequences are
verified at the CDB/validation/state level only. macOS device-cache
flush reports unsupported until the guarded DKIOCSYNCHRONIZECACHE
ioctl exists upstream (xsh#1817); Linux uses `blockdev_flush`.

## TOOL-48 production cutover

`tool disk` dispatches from the shell launcher (`packaging/scripts/tool`, installed as
`tool`; it replaced the thin Python shim in TOOL-61) to the XSH entry in `src/tool/disk_xsh/` (the same
files symlinked under `xsh/disk/` for development, shipped in the
wheel as package data). The shim resolves the entry and the pinned
XSH runtime (hash-verified download into `~/.cache/tool-xsh/` on
first use, or `TOOL_XSH`/`TOOL_DISK_ENTRY` overrides) and inherits
stdio, so prompts, progress and Ctrl-C behavior stay in the terminal.
The top-level `tool --help` listing still comes from an argparse
registration in `cli.py` kept byte-identical to the frozen fixture;
disk argument parsing itself lives only in the XSH entry, including
argparse error shapes (top-level unrecognized-argument errors,
subcommand usage blocks, mutex and invalid-value messages).

The entry's unprivileged parent validates privileges (`sudo -v` on
macOS, `sudo`/`doas` probe on Linux), selects and revalidates
targets, handles confirmations and the interactive picker, unmounts
and holds the Linux automount-inhibit marker, then spawns itself
under sudo as a worker bound to the attachment identity and geometry.
The worker re-derives identity, revalidates before every workload
and during destructive passes, prints the same banners and result
lines, and writes per-target partial reports that the parent merges
into the final JSON. Report schema keys are unchanged except
`fio_version`, which now reads `"native"`. Intentional output
divergences: the verify-only header no longer mentions fio, and
integrity result lines report `n/a` latencies (the native engine
does not sample per-block latencies for integrity passes) where fio
reported measured percentiles.

Deleted at cutover: the Python `tool.disk` package (core, backends,
ATA, shred worker, preflight), the Python disk test files (native
suites and `make disk-contract` replace them), and the fio fixture
generator (`xsh/disk/fixtures/generate.py`); frozen entry-case and
help fixtures remain the differential oracle. CI runs
`make disk-contract disk-io disk-safety disk-workloads
disk-integrity disk-shred` on macOS and Linux without fio installed.

Hardware proofs on the attached SD card (`/dev/disk4`, 1.85 GiB):
native `bench` with a schema-identical report, sampled `qualify`
PASS including the flush-device-cache note, `--verify-only
--sampled` PASS against that data, naive `shred` completion through
the installed shim, and a full-device `qualify` PASS (6m 49s integrity pass over the full 1.85 GiB, exit 0; see TOOL-41). One
real bug surfaced and was fixed during proofing: the XSH file sync
path issues an ioctl that raw character devices reject (ENOTTY);
`diskio.flush` now tolerates that refusal on `/dev/` nodes only,
while regular-file flush failures still surface. The physical
power-cycle reinsert step was not performed; verify-only ran against
the same attachment.

## Hardware gate

TOOL-41 ran on the spare 2 GB SD card (`disk4`, physical, ejectable,
SMART not supported) during TOOL-48 on 2026-12-29: `list`/`info`
byte-identical to the Python implementation, native `bench`,
sampled and full `qualify` PASS (full integrity 6m 49s, exit 0),
`--verify-only --sampled` PASS against the same attachment, and
naive `shred` completion. Still open: the physical power-cycle
reinsert step, ATA erase/recovery on real ATA hardware (the SD
reader is not an ATA device), and Linux destructive runs against a
real block device.

## TOOL-62 qualification reopening (2026-12-29)

TOOL-42–48 closure was premature. Audit found: the payload pattern
depended only on `(seed + offset) % 256`, so blocks aliased at a
256-byte stride and stale or misdirected writes were undetectable;
production `--verify-only` generated a fresh seed instead of
recovering run identity from media (and opened the device writable),
so it could never pass end-to-end; `diskio.flush` tolerated device
sync refusals as success, converting unconfirmed flushes into
persistence evidence; and the originally required read-only legacy
fio verification was never implemented.

Landed since: typed flush outcomes (`Confirmed`/`Unsupported`/
`Failed`) across integrity, qualify, and shred, with unsupported or
failed flushes failing distinctly; integrity format v2 (one logical sector per header with a fresh
32-byte per-run nonce, position-dependent payloads, header committed only after a
confirmed data flush, mixed-run refusal) with counterfeit-capacity,
stale, aliased, ignored-write, truncated-media, and corruption
negative controls; verify-only recovering identity from media over
read-only handles; and a stateless read-only legacy fio crc32c
decoder (header crc over 44 bytes, data crc with fio's unfinalized
crc32c) validated against fixtures generated independently with a
from-source fio 3.42 build.

Historical evidence for the previous payload format (2026-12-30):
xsh#1823 merged and released (release-72cf45b2 pinned), diskio
adopted positioned I/O and DKIOC-confirmed flush, and sampled
qualification PASSed on the expendable SD card below, including
`flush-device-cache PASS` and a cross-process read-only
verify-only PASS. Qualification evidence is sampled-scope on one
SD card; a full-device PASS is not yet recorded.

### Integrity acceptance (TOOL-69)

The v2 header retains its 96-byte record and CRC. The payload identifier
at byte 20 is now 3. The run nonce seeds ChaCha20, the absolute transfer
offset selects the stream, and the block counter advances every 64 bytes.
The seed is public. This pattern detects misplaced data and provides no
authentication. The old identifier 2 is refused because its repeating
tiles cannot distinguish sector aliases. Legacy fio CRC32C images remain
readable as a separate format.

The worker revalidates the attachment before each extent in both passes.
All writes precede readback so later writes cannot invalidate an earlier
result. The sampled planner includes the final logical sector.
`make disk-integrity` exercises the launcher, confirmation, worker,
exit status and JSON verdicts against disposable images. The test stages
the production modules with an image inventory in place of the OS backend.
Physical persistence after power removal remains a separate TOOL-41 check.

### TOOL-64 fio differential matrix (2026-12-29)

Paired interleaved runs (5 pairs/workload, median) of the native
workload engine vs a from-source fio 3.42 oracle, same 512 MiB image
file, `psync`/`iodepth=1`, 3s per run, macOS arm64, buffered (no
direct) with the older runtime that preceded the macOS F_NOCACHE
support in laputa-systems/xsh#1823. Runner
`xsh/disk/matrix.xsh` (manual scenario, not in `make test`).

| workload | native iops | fio iops | ratio | native MiB/s | fio MiB/s |
|---|---|---|---|---|---|
| seq-read-1m | 11448.0 | 4795.4 | 2.387 | 11447.99 | 4797.00 |
| rand-read-4k | 77938.3 | 46189.3 | 1.687 | 304.45 | 180.49 |
| seq-write-1m | 6062.3 | 5486.5 | 1.105 | 6062.27 | 5488.33 |
| rand-write-4k | 58589.9 | 46471.8 | 1.261 | 228.87 | 181.59 |
| rand-70r30w-4k | 78197.2 | 46084.6 | 1.697 | 305.46 | 180.08 |

These buffered results describe a regular file using the page cache.

### Direct I/O on macOS arm64 (TOOL-69)

XSH `72cf45b2` maps direct I/O to F_NOCACHE. The direct comparison
with fio 3.42 used a disposable 512 MiB regular file, five interleaved
three-second pairs per workload, psync and queue depth one. The table
shows the median and range of paired native/fio IOPS ratios on a busy
host. Sequential reads were consistently slower. Write measurements
varied widely. These measurements establish neither physical-device
throughput nor general performance parity.

| Workload | Median | Range |
|---|---:|---:|
| Sequential read, 1 MiB | 0.624 | 0.588–0.697 |
| Random read, 4 KiB | 0.888 | 0.778–0.972 |
| Sequential write, 1 MiB | 1.205 | 0.543–1.531 |
| Random write, 4 KiB | 0.874 | 0.270–0.888 |
| Random 70/30, 4 KiB | 0.862 | 0.814–0.983 |

To reproduce, use the XSH path printed by
`bootstrap/xsh-products .work/tmp/products.json` and put fio 3.42 on
PATH. Run the following from the checkout with a new disposable path.
The matrix overwrites the image.

```sh
MATRIX_DIRECT=1 "$XSH" xsh/disk/matrix.xsh -- .work/tmp/direct.img
```

### Requalification gate summary (2026-12-29)

Locally provable P0/P1 items from the TOOL-42–61 reopening are landed:
integrity v2 (offset-bound nonce records, header committed only after
confirmed flush), media-recovered read-only verify-only, read-only
legacy fio crc32c verification against independently generated fio
3.42 fixtures, typed flush outcomes (confirmed/unsupported/failed),
unqualified presentation of destructive paths, XSH launcher dispatch
with shell-only bootstrap, CI without Python/uv provisioning, and
the fio differential matrix above. Linux CI failure was resolved
upstream (native AAC loudnorm) with no acceptance weakened; CI is
green on ubuntu-26.04-arm and xcode-27 (macOS runner acquisition
flake aside, rerun green on 8735b7f).

TOOL-63 is closed: xsh#1823 merged (c557deb03), pinned at
release-72cf45b24b4dbb02ef9ff7f34cef86637dbacdd2, diskio adopted it
(positioned read_at_fd/write_at_fd, fsync_fd, sync_disk_cache_fd),
full local suites pass on the new runtime (make lint; make test:
89 movies + 3 bench + 73x6 disk).

Previous payload format only. Expendable SD card (/dev/disk4, 1.99 GB, Built-in SDXC Reader):
`tool disk qualify --sampled --seconds 2 disk4` PASSed (exit 0):
20 sampled integrity regions verified, `flush-device-cache PASS`
(DKIOCSYNCHRONIZECACHE confirmed by the reader). A separate
read-only process then ran `tool disk qualify --verify-only
--sampled --seconds 2 disk4` and PASSed, recovering the run nonce
from media headers. The card is slow (~4 MB/s writes), which is
why the earlier unbounded run (30s benches) exceeded its time
bound with no verdict and no header committed. Full-device PASS,
external-SSD evidence, and the mid-run swap refusal remain open
under TOOL-41.
