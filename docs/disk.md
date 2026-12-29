# `tool disk`

`disk` lists physical disks and inspects, scans, benchmarks or qualifies one of them. `fio` does the I/O.

| Command | Use | Writes to the disk |
|---|---|---|
| `tool disk` | List physical disks and whether each can be qualified. | No |
| `tool disk info` | Show identity, geometry, transport, medium and SMART status. | No |
| `tool disk scan` | Read every byte and report I/O errors. | No |
| `tool disk bench` | Measure 1 MiB sequential and 4 KiB random reads. | No |
| `tool disk qualify` | Benchmark, then write and verify the full capacity. | **Erases it** |
| `tool disk qualify --verify-only` | Check the data an earlier qualification wrote. | No |
| `tool disk qualify --sampled` | Benchmark, then write and verify sampled regions (~2% of capacity). | **Overwrites sampled regions** |

Requires macOS 26 or newer, or Linux. Every command except the list and `info` also needs `fio` 3.42 or newer (`brew install fio` on macOS, your package manager on Linux) and root privileges through `sudo` or `doas`.

Pass `diskN` or `/dev/diskN` on macOS, `sdb`, `nvme0n1`, `mmcblk0` or `/dev/<identifier>` on Linux, or omit the disk for an interactive picker. Repeat identifiers to process several disks in one call, for example `tool disk info sdb sdc sdd`: disks run sequentially, every disk is validated before any work starts, and one disk's failure does not stop the others. The interactive picker still selects one disk. Partition identifiers are rejected. `--seconds N` sets the length of each performance workload. `--report PATH` writes a new JSON file with each disk's description and workload results (throughput, IOPS, latency percentiles, error count) under `disks`; an existing file is refused.

## Reading a disk

`info`, `scan` and `bench` accept any physical whole disk, including the internal one. They open it read-only and leave its volumes mounted, so other activity on the disk affects `bench` results. `scan` and `bench` accept `--unmount` to unmount the disk first and leave it unmounted, which gives the cleanest measurements on a freshly plugged-in drive; `qualify` always unmounts. Whenever a command works on an unmounted disk it leaves a per-process marker under `/run/tool-disk-automount-inhibit/` on Linux, containing that attachment's disk sequence and device name. The automounter skips only a matching device, so other drives can still mount; the marker is removed when the command exits. `scan` continues past read errors and fails if it finds any.

Most USB bridges do not pass SMART through to macOS. `info` then reports it as unavailable, which says nothing about the disk's health. On Linux, `info` reads a SMART pass/fail status through `smartctl` when it is installed; without it, or when the command fails or cannot read a status, SMART is reported unavailable. `info` does not show SMART attributes or logs. On Linux, `info` and the disk list also show a USB disk's negotiated link speed and bus path (root bus, hub, port) from sysfs when available, which helps identify possible link or hub limits but does not by itself identify the cause of slow I/O.

## Interpreting health results

Report observations before causes. Include the model, connection speed and path, workload, throughput and latency, integrity coverage, and kernel errors seen during the same run. Separate a performance recommendation from a health verdict.

- `SMART: unavailable` does not say whether the drive lacks SMART, `smartctl` is missing, or the USB bridge prevents access. Check the host tool and, when useful, `smartctl --scan-open`; report only the cause you verified. A SMART pass based on attributes is narrower than a complete device report if the bridge cannot return status or logs.
- `qualify PASS` is an integrity result for the coverage described above, not a diagnosis of health or performance.
- Normal reads with very slow writes support a write-path bottleneck, but do not identify whether it is the device, its controller, bridge, or host. A wait in `blk_mq_get_tag` identifies block-queue waiting, not NAND wear. No kernel errors means none were logged during that interval; it does not rule out internal device stalls. USB identifiers and serials do not prove authenticity.
- Treat wear, counterfeit capacity, and controller failure as hypotheses until a measurement distinguishes them. Retiring a drive for unacceptable speed can be reasonable even when sampled integrity passes; do not label it a health failure without evidence of errors or failing health data.

## Qualifying a disk

**`qualify` erases the selected disk. Check the identifier before confirming.**

The target must be a physical, writable, removable or external whole disk, and must not back the running system. Missing or malformed evidence refuses the disk. `qualify` asks for an exact `ERASE <identifier>` (`VERIFY <identifier>` with `--verify-only`) per disk, unmounts the disk and leaves it unmounted; with several disks, all are validated before the first confirmation, and aborting a later confirmation leaves earlier disks already qualified.

Before each workload it checks that:

- the disk is still the same attachment, by its I/O Registry entry ID on macOS or kernel `diskseq` on Linux. Swapping or replugging media changes the ID, even for an identical model with the same identifier. The ID does not identify a disk across separate runs.
- the disk is still eligible
- no partition, or APFS volume stored on the disk, is mounted

After the performance workloads, `qualify` writes data across the whole device and verifies it with CRC32C. Capacity that is not a multiple of 1 MiB gets a separate `-tail` pass, and a pass fails unless it covered every byte. Each run uses a new random seed, so a disk that silently ignores writes cannot pass on data from an earlier run. Verification continues past bad blocks and prints a line for each. Finally the device's write cache is flushed; a device without that command is noted, not failed.

`--sampled` trades completeness for time on large disks: the integrity pass writes and verifies about 2% of the capacity in 20 regions spread across the device, including the final region at the very end, instead of every byte. It keeps the benchmarks and the fresh-seed verification, and the output states the sampled percentage, but it is not a full erase and cannot prove unsampled blocks. Small disks (512 MiB or less) are always covered in full. `--verify-only --sampled` re-checks the same sampled regions after a power cycle.

Ctrl-C waits for fio to stop, then exits 130 without a report. An interrupted `qualify` leaves the disk partly overwritten and unmounted.

I/O and verification errors fail qualification. Performance has no pass grade.

To check that the data survives a power cycle:

```sh
# macOS: diskutil eject /dev/disk4. Linux: the disk is already unmounted; just remove it.
# Reinsert the disk and check its current identifier.
uv run tool disk
uv run tool disk qualify --verify-only disk4
```

`--verify-only` accepts data from any earlier qualification; it cannot tell which run wrote it.

## Testing without hardware

`tests/test_disk_image.py` runs the real commands and real fio against an attached macOS disk image. This covers geometry, flushing, corruption, mounts and identity. It does not cover USB bridges, SMART, device-level I/O errors or performance. `tests/test_disk_linux.py` covers the Linux backend against fake sysfs trees; the Linux `qualify` path (unmount, write, flush) itself is not yet exercised against real hardware in tests.
