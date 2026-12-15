Prefix: TOOL
Next: 41

# Backlog: tool

### TOOL-26 · P3 · sd identifies the target by descriptive properties and cannot see remounted partitions

- **Area:** sd · lifecycle
- **Where:** src/tool/sd/core.py
- **Problem:** Each fio launch revalidates through `same_device`, which compares descriptive properties (model, size, protocol), not a unique identity, so a same-model, same-size replacement that reuses the disk number passes. Partition remounts are now caught by the `diskutil list -plist` check in `revalidate_target`. The suite does stop after a failed workload, which bounds both windows.
- **Recommendation:** Bind the run to a stable unique identity. Checked 2026-12-13 on this host: `diskutil info -plist` for a real external disk exposes no DiskUUID/MediaUUID key, only IORegistryEntryName (descriptive), so the identity half still needs SD-reader evidence showing which field macOS 26 reports. Test a same-property swap, asserting no later fio starts.
- **Fix with:** os-boundaries
- **Effort:** M
- **Blocked by:** hardware: SD reader attached to this host showing which diskutil field is a stable unique identity


