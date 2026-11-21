Prefix: DSLP
Next: 6

Deslop campaign backlog ([plan](https://github.com/laputa-systems/stuff/blob/main/docs/campaigns/deslop.md), tier Calibration). One agent works this file with the `deslop` skill: take the lowest-numbered open ticket whose area does not start with `Needs owner ·`. After DSLP-5, work the open P1 and P2 findings, then fill in `## Report` below.

## Report

The local native-tool pass used FFmpeg 9.0.2 and a task-local build of
fio 3.42 at `ab77643023f5d7e3c1b71a7576a564f368bf577a`. The generated-tone
test failed on the original loudness command. The null muxer repaired
the measurement, and FFmpeg's device table enabled the remaining
audio fixture.

With the repaired pytest-parallel wheel from `3e513b8`, native
coverage.py 7.16.1 ran the full suite with two workers. All 750 tests
and five fio subtests passed. Both raw worker files recorded branch
data from Toolbox before combination. The combined report covered
5,420 of 7,313 statements and 1,572 of 2,428 branches. The wheel and
coverage settings are recorded in the
[calibration report](https://github.com/laputa-systems/stuff/blob/main/docs/campaigns/deslop-m2.md).
Hosted qualification requires Actions billing recovery.

**Ground (DSLP-1, campaign base fcc8ec6, step base 2067bb2).** Hosted Actions cannot start any job on this repository (account billing); every run since at least 2026-11-15 is red on `main` too, so the owner set the merge gate to local `make lint` and `make test` on macOS arm64 plus a Debian trixie arm64 container. The browser extra now resolves shadowdriver at `../../d/shadowdriver/py` (#16), and both workflows mirror that layout; `lint.yml` previously had no shadowdriver checkout and its uv pin was 0.13.5 against the dev group's 0.13.7. The Ubuntu ffmpeg step matched `ubuntu-latest` while the matrix runs `ubuntu-26.04-arm`, so Linux CI never installed ffmpeg; it now keys on `runner.os`. CI installs no fio, so the four fio integration tests skip there. Locally the usr-installed ffmpeg-build `tools` pair lacks most filters toolbox calls, filed upstream as ffmpeg-build FFB-6. `gha-test-workflow` reports no findings. Timings are in AGENTS.md `## Verification`; the host was at load 49, so the cold and warm numbers are noisy. Python is 18.9k code lines (11.2k source, 14.5k tests by loc). No vendored trees; `src/tool/movies/legacy_assets/` has no reference and goes to Dead code.

## Tickets

### DSLP-2 · P2 · Diagnose: ultrareview into this backlog

- **Area:** deslop · diagnose
- **Where:** whole repository
- **Problem:** No review has ranked this repository's risks for the deslop pass.
- **Recommendation:** Run the deslop Diagnose step. Accept: the diff touches only docs, comments, and this file, and every finding names its Fix with.
- **Fix with:** deslop
- **Effort:** S

### DSLP-3 · P2 · Types: strict profile and typing findings

- **Area:** deslop · types
- **Where:** type checker and lint configuration; Python sources
- **Problem:** The strict-profile candidates in the deslop skill's tools reference have not been measured here.
- **Recommendation:** Run the deslop Types step. Accept: clean at the adopted profile, escape hatches not increased, witnesses recorded.
- **Fix with:** deslop
- **Effort:** M

### DSLP-4 · P2 · Tests: coverage, boundary gaps, mutation

- **Area:** deslop · tests
- **Where:** test suites and CI
- **Problem:** Coverage and mutation results are unmeasured; no deslop mutation lane exists. Calibration (2026-11-15): coverage runs serially (pytest -p no:pytest_parallel --cov=src --cov-branch), 68% line and branch combined in 27s; pytest-parallel cannot collect coverage across workers yet (its own DSLP backlog). mutmut is a scratch install from upstream (stuff STUF-83).
- **Recommendation:** Run the deslop Tests step. Accept: no undispositioned survivor in critical code, the test cost budget holds, and the lane is green where the tools are mirrored.
- **Fix with:** deslop
- **Effort:** M

### DSLP-5 · P2 · Dead code: tools and debloat

- **Area:** deslop · dead code
- **Where:** whole repository
- **Problem:** No dead-code scan has run.
- **Recommendation:** Run the deslop Dead code step. Accept: tools clean or allowlisted with reasons; walk-backs filed as Needs owner tickets.
- **Fix with:** deslop
- **Effort:** M

