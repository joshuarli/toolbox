# Roadmap

This is the single plan for this repository. No campaign is active; open work is in [TODO.md](../TODO.md).

The music commands and their curation campaign left this repository in `1d6ed2e`. Read the old plan with `git show 1d6ed2e^:docs/roadmap.md`.

The verified Apple-native movie workflow is described in [movies-encoding.md](movies-encoding.md). Qualifying its initial fidelity thresholds and the 2× wall-time target across a representative library (grain, animation, darkness, fast motion, HDR, and previously compressed inputs) remains open.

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
