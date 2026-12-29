Prefix: TOOL
Next: 68

# Backlog: tool

### TOOL-63 · P1 · resolve xsh#1816/#1817: positioned raw-fd I/O and guarded macOS device flush primitives

- **Area:** disk · stdlib
- **Where:** upstream laputa-systems/xsh (unix/fs stdlib), src/tool/disk_xsh/diskio.xsh consumers
- **Problem:** Reopens TOOL-43 in part. Toolbox still seeks+reads/writes raw descriptors (non-atomic position) and cannot confirm flush on macOS raw devices (DKIOCSYNCHRONIZECACHE unavailable), so persistence evidence on macOS is unconfirmed. Issues laputa-systems/xsh#1816 and #1817 are open.
- **Recommendation:** Smallest reusable upstream primitives: positioned read/write on raw unix descriptors; fsync-by-fd plus guarded DKIOCSYNCHRONIZECACHE flush returning typed confirmed/unsupported/failed outcomes. Address macOS uncached semantics explicitly. Pin released upstream after upstream tests; Toolbox consumes, no local workaround that fakes confirmation.
- **Acceptance:** Upstream tests pass for new primitives; Toolbox diskio uses positioned I/O and typed flush outcomes; macOS device-cache flush either confirmed via ioctl or reported unsupported (never success); disk-io task covers short I/O/EINTR/EIO and flush failure.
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

