Prefix: TOOL
Next: 42

# Backlog: tool

### TOOL-41 · P3 · disk commands have never run against physical media

- **Area:** disk · qualification
- **Where:** src/tool/disk/core.py, src/tool/disk/macos.py
- **Problem:** `tool disk` is proven only against attached disk images. On real USB and SD devices these remain unverified: the cache-flush ioctl, a changed I/O Registry ID after a card swap in the same reader, `scan` continuing past real read errors, raw reads of the internal disk under sudo, and what `SolidState` and `SMARTStatus` report.
- **Recommendation:** Run `info`, `scan`, `bench` and `qualify` on a spare SD card and an external SSD. Swap an identical card during a run and confirm the next workload is refused.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** hardware: a spare SD card with reader and an external drive
