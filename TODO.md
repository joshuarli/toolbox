Prefix: TOOL
Next: 41

# Backlog: tool

### TOOL-26 · P3 · sd identifies the target by descriptive properties and cannot see remounted partitions

- **Area:** sd · lifecycle
- **Where:** src/tool/sd/__init__.py:599-622, src/tool/sd/__init__.py:680-702
- **Problem:** Each fio launch now revalidates through `same_device`, which compares descriptive properties (model, size, protocol), not a unique identity, so a same-model, same-size replacement that reuses the disk number passes. The unmounted check reads the whole-disk entry, whose `MountPoint` is "" on real diskutil (checked on this host's disk0) even while partitions are mounted, so a partition remounted after `unmountDisk` is not detected. The suite does stop after a failed workload, which bounds both windows.
- **Recommendation:** Bind the run to a stable unique identity (DiskUUID/MediaUUID or the IORegistry entry ID) once real-device evidence shows which field macOS 26 reports for SD readers, and check partition mount state via `diskutil list -plist diskN` before each launch. Test a same-property swap and a remounted partition, asserting no later fio starts.
- **Fix with:** os-boundaries
- **Effort:** M

### TOOL-40 · P3 · restore hosted qualification for Linux and macOS

- **Area:** verification · hosted runs
- **Where:** .github/workflows/ci.yml; https://github.com/joshuarli/toolbox/actions/runs/45438265393
- **Problem:** The latest hosted qualification did not run: the Linux job was blocked by account billing and the macOS job was not acquired by a hosted runner. Local verification does not establish a successful hosted run.
- **Recommendation:** Resolve account billing and runner availability, then run the existing hosted qualification and inspect the results.
- **Fix with:** none
- **Effort:** S

### TOOL-39 · P4 · no benchmark covers the outcomes toolbox's own code decides

- **Area:** bench · coverage
- **Where:** repository (no bench target or harness); AGENTS.md `## Verification` (performance workload: none)
- **Problem:** No representative benchmark covers CLI startup. Regressions in these paths are difficult to detect and attribute.
- **Recommendation:** When changing these paths, add a representative paired workload for CLI startup with a completed-work check and interleaved baseline and candidate samples; use profiling and query plans for attribution.
- **Fix with:** make-it-fast
- **Effort:** M
