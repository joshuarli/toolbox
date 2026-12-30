# `tool disk`

`disk` lists physical disks and inspects, scans, benchmarks or qualifies one of them. A native XSH engine does the I/O; no `fio` binary or Python disk modules are involved.

| Command | Use | Writes to the disk |
|---|---|---|
| `tool disk` | List physical disks and whether each can be qualified. | No |
| `tool disk info` | Show identity, geometry, transport, medium and SMART status. | No |
| `tool disk scan` | Read every byte and report I/O errors. | No |
| `tool disk bench` | Measure 1 MiB sequential and 4 KiB random reads. | No |
| `tool disk qualify` | Benchmark, then write and verify the full capacity. | **Erases it** |
| `tool disk qualify --verify-only` | Check the data an earlier qualification wrote. | No |
| `tool disk qualify --sampled` | Benchmark, then write and verify sampled regions (~2% of capacity). | **Overwrites sampled regions** |
| `tool disk shred` or `--naive` | Scramble partition maps, partition edges and scattered regions. Data may be recoverable. | **Destructive** |
| `tool disk shred --ata` | Run the drive's ATA Enhanced Security Erase when supported. | **Erases it** |
| `tool disk shred --overwrite` | Write one zero pass across the full capacity, then verify every byte by reading it back. | **Erases it** |

Requires macOS 26 or newer, or Linux, on arm64 (macOS) or arm64/x86_64 (Linux). The XSH sources ship inside the `tool` package (`src/tool/disk_xsh/` in the repository); the first `tool disk` run downloads the pinned, hash-verified XSH runtime into `~/.cache/tool-xsh/` and reuses it afterwards. `scan`, `bench`, `qualify` and `shred` need root privileges through `sudo` or `doas`: the command starts unprivileged, validates privileges, then re-executes the same XSH entry under `sudo` for raw or destructive work, passing the selected disk's attachment identity and geometry. Disk inspection, SMART status and erasing use toolbox code and do not call `smartctl`, TestDisk or `fio`.

Pass `diskN` or `/dev/diskN` on macOS, `sdb`, `nvme0n1`, `mmcblk0` or `/dev/<identifier>` on Linux, or omit the disk for an interactive picker. Repeat identifiers to process several disks in one call, for example `tool disk info sdb sdc sdd`: disks run sequentially, every disk is validated before any work starts, and one disk's failure does not stop the others. The interactive picker still selects one disk. Partition identifiers are rejected. `--seconds N` sets the length of each performance workload. `--report PATH` writes a new JSON file with each disk's description and workload results (throughput, IOPS, latency percentiles, error count) under `disks`; an existing file is refused.

## Reading a disk

`info`, `scan` and `bench` accept any physical whole disk, including the internal one. They open it read-only and leave its volumes mounted, so other activity on the disk affects `bench` results. `scan` and `bench` accept `--unmount` to unmount the disk first and leave it unmounted, which gives the cleanest measurements on a freshly plugged-in drive; `qualify` always unmounts. Whenever a command works on an unmounted disk it leaves a per-process marker under `/run/tool-disk-automount-inhibit/` on Linux, containing that attachment's disk sequence and device name. The automounter skips only a matching device, so other drives can still mount; the marker is removed when the command exits. `scan` continues past read errors and fails if it finds any.

Most USB bridges do not pass SMART through to macOS. `info` then reports it as unavailable, which says nothing about the disk's health. On Linux, `info` reads ATA SMART pass/fail status through built-in ATA pass-through when the bridge and device permit it; other protocols, permissions, and bridges that block pass-through report SMART unavailable. `info` does not yet show SMART attributes or logs. On Linux, `info` and the disk list also show a USB disk's negotiated link speed and bus path (root bus, hub, port) from sysfs when available, which helps identify possible link or hub limits but does not by itself identify the cause of slow I/O.

## Shredding a disk

By default, `shred` (`--naive`) writes random bytes to the first and last 8 MiB of the disk, including typical MBR and primary and backup GPT locations. It also targets the first and last 2 MiB of each partition the OS reports before writing. It divides the disk into up to 256 equal regions and picks a random 256 KiB span in each. Overlaps count once. A large disk gets at most 80 MiB plus 4 MiB per partition. Small disks can be overwritten entirely.

This mode flushes writes without reading them back. If a flush fails — or the device has no flush command, leaving persistence unconfirmed — the command reports failure, because unconfirmed writes are not evidence the changes persisted. A write failure instead identifies the affected chunk by its starting byte and length. **Files and backup metadata may still be recoverable.** Use it to disrupt ordinary mounting, never to protect sensitive data. For example, `tool disk shred /dev/sdg` requires typing `SHRED sdg` after checking the displayed disk identity. The disk stays unmounted.

`shred --ata` uses the drive's ATA Enhanced Security Erase through built-in Linux ATA pass-through. It first checks the device's reported support, security state and erase estimate; if the bridge blocks those commands, it refuses without writing. The firmware reports completion when its erase finishes. The command sets a temporary ATA password as required by the protocol. If interrupted after that password is set, reconnect the disk and run `tool disk shred --recover <identifier>` only for an erase started by toolbox; recovery clears the temporary password but does not prove that an interrupted erase finished. The exact `SHRED <identifier>` confirmation is required, and the disk is left unmounted.

`--overwrite` selects one host zero pass, a cache flush and complete read-back verification. This can take hours on a large disk and cannot clear hidden or remapped sectors. Flash wear levelling can keep old copies outside the host-addressable range, so a host overwrite does not provide purge-level assurance. `--multi-pass` and `--crypto-erase` are explicit not-yet-implemented modes and refuse before modifying the disk.

## Interpreting health results

Report observations before causes. Include the model, connection speed and path, workload, throughput and latency, integrity coverage, and kernel errors seen during the same run. Separate a performance recommendation from a health verdict.

- `SMART: unavailable` does not say whether the drive lacks SMART or the USB bridge, protocol or permissions prevent access. `info` currently reads only ATA SMART pass/fail status, not attributes or logs.
- `qualify PASS` is an integrity result for the coverage described above, not a diagnosis of health or performance. It also requires every flush to be **confirmed**: an unsupported or failed flush fails qualification, because unconfirmed writes are not persistence evidence. The pinned runtime supports guarded macOS device flushes. Physical power-cycle qualification remains open under TOOL-41.
- Normal reads with very slow writes support a write-path bottleneck, but do not identify whether it is the device, its controller, bridge, or host. A wait in `blk_mq_get_tag` identifies block-queue waiting, not NAND wear. No kernel errors means none were logged during that interval; it does not rule out internal device stalls. USB identifiers and serials do not prove authenticity.
- Treat wear, counterfeit capacity, and controller failure as hypotheses until a measurement distinguishes them. Retiring a drive for unacceptable speed can be reasonable even when sampled integrity passes; do not label it a health failure without evidence of errors or failing health data.

## Qualifying a disk

**`qualify` erases the selected disk. Check the identifier before confirming.**

The target must be a physical, writable, removable or external whole disk, and must not back the running system. Missing or malformed evidence refuses the disk. `qualify` asks for an exact `ERASE <identifier>` (`VERIFY <identifier>` with `--verify-only`) per disk, unmounts the disk and leaves it unmounted; with several disks, all are validated before the first confirmation, and aborting a later confirmation leaves earlier disks already qualified.

Before each workload it checks that:

- the disk is still the same attachment, by its I/O Registry entry ID on macOS or kernel `diskseq` on Linux. Swapping or replugging media changes the ID, even for an identical model with the same identifier. The ID does not identify a disk across separate runs.
- the disk is still eligible
- no partition, or APFS volume stored on the disk, is mounted

After the timed workloads, `qualify` writes every selected extent before reading any of them back. Each header occupies one logical sector (512 or 4096 bytes) and carries the same fresh run identity. The payload changes with position even within a single transfer. The worker confirms a data flush before committing each header, then flushes the header and checks the device cache again at the end. Timed workloads use complete transfers. Full integrity coverage includes any trailing partial MiB in a separate `-tail` extent.

The worker counts mismatches within an extent and reports the first affected transfer. An I/O error, incomplete coverage, mismatched identity or corrupt data fails the command with exit 1 and sets `passed` to false on the affected result, disk and report. Verification stops after the failing extent. Images written with the earlier repeated-tile v2 payload require a new destructive qualification. Read-only verification rejects them without modifying the media.

`--sampled` trades completeness for time on large disks: the integrity pass writes and verifies about 2% of the capacity in 20 regions spread across the device, including the final region at the very end, instead of every byte. It keeps the benchmarks and the nonce-bound verification, and the output states the sampled percentage, but it is not a full erase and cannot prove unsampled blocks. Small disks (512 MiB or less) are always covered in full. `--verify-only` (with or without `--sampled`) opens the device read-only, recovers the run identity from the on-media headers, and re-checks exactly the regions a previous qualification wrote, after a power cycle or in a fresh process; it also verifies media written by the legacy fio-based qualification (crc32c verify headers) read-only, and refuses unknown or mixed formats.

Ctrl-C stops the current I/O operation, writes no report and exits 130; a second Ctrl-C exits without waiting. An interrupted `qualify` leaves the disk partly overwritten and unmounted.

I/O and verification errors fail qualification. Performance has no pass grade.

To check that the data survives a power cycle:

```sh
# macOS: diskutil eject /dev/disk4. Linux: the disk is already unmounted; just remove it.
# Reinsert the disk and check its current identifier.
tool disk
tool disk qualify --verify-only disk4
```

Repeat `--sampled` if the original run used it. For current records,
`--verify-only` checks that every selected extent belongs to one run.
Without an external record of the expected identity, it cannot tell
whether a complete, consistent image came from the most recent run.
Legacy fio records lack a shared run identity.

## Testing without hardware

`make disk-contract` runs the frozen differential fixtures (inventory output, identifier normalization and help text) against the XSH entry. `make disk-io`, `disk-safety`, `disk-workloads`, `disk-integrity` and `disk-shred` run the native XSH suites over scratch files and fake sysfs trees, including scratch-file scan, bench, qualify-integrity and shred executions. Real-hardware qualification remains a manual gate: run `qualify`, power-cycle, then `qualify --verify-only` on attached media.
