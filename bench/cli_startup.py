#!/usr/bin/env python3
"""Paired CLI startup benchmark: interleaved baseline/candidate wall time.

Each sample runs `python -m tool --help` and checks the work completed
(exit 0 plus the program description on stdout). With --ref, the baseline
runs from a detached worktree at that revision while the candidate runs
from this checkout; samples interleave baseline/candidate to share host
load. Without --ref, only the current tree is measured.

The report gives per-run wall time, the tool.cli cumulative import time,
medians, and the candidate/baseline ratio.
"""

from __future__ import annotations

import argparse
import statistics
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Sample:
    label: str
    wall_seconds: float
    cli_cumulative_ms: float | None
    completed: bool


def completed_work(result: subprocess.CompletedProcess[str]) -> bool:
    return result.returncode == 0 and "Focused personal command-line tools." in result.stdout


def tool_cli_cumulative_ms(stderr: str) -> float | None:
    for line in stderr.splitlines():
        head, _, name = line.rpartition("|")
        if name.strip() == "tool.cli":
            _, _, cumulative_us = head.partition("|")
            return float(cumulative_us.strip()) / 1000
    return None


def measure(label: str, src: Path) -> Sample:
    start = time.perf_counter()
    result = subprocess.run(
        [sys.executable, "-X", "importtime", "-m", "tool", "--help"],
        capture_output=True,
        text=True,
        timeout=120,
        env={"PYTHONPATH": str(src), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
    )
    return Sample(
        label=label,
        wall_seconds=time.perf_counter() - start,
        cli_cumulative_ms=tool_cli_cumulative_ms(result.stderr),
        completed=completed_work(result),
    )


def median(values: list[float]) -> float:
    return statistics.median(values)


def report(samples: list[Sample]) -> str:
    lines = ["label  wall_s  cli_cumulative_ms  completed"]
    for sample in samples:
        cli = f"{sample.cli_cumulative_ms:.1f}" if sample.cli_cumulative_ms is not None else "-"
        lines.append(f"{sample.label}  {sample.wall_seconds:.3f}  {cli}  {sample.completed}")
    baselines = [s.wall_seconds for s in samples if s.label == "baseline"]
    candidates = [s.wall_seconds for s in samples if s.label == "candidate"]
    if baselines and candidates:
        base, cand = median(baselines), median(candidates)
        lines.append(f"median wall: baseline={base:.3f}s candidate={cand:.3f}s ratio={cand / base:.2f}x")
    elif candidates:
        lines.append(f"median wall: candidate={median(candidates):.3f}s")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Paired CLI startup benchmark.")
    parser.add_argument("--runs", type=int, default=5, help="samples per side (default: 5)")
    parser.add_argument("--ref", default=None, help="baseline git revision (default: measure current tree only)")
    args = parser.parse_args(argv)

    repo = Path(__file__).resolve().parents[1]
    candidate_src = repo / "src"
    baseline_src = candidate_src
    cleanup = None
    if args.ref is not None:
        worktree = Path(tempfile.mkdtemp(prefix="tool-bench-"))
        subprocess.run(
            ["git", "-C", str(repo), "worktree", "add", "--detach", str(worktree), args.ref],
            check=True,
            capture_output=True,
            text=True,
        )
        baseline_src = worktree / "src"
        cleanup = worktree

    try:
        samples = []
        for _ in range(max(1, args.runs)):
            if args.ref is not None:
                samples.append(measure("baseline", baseline_src))
            samples.append(measure("candidate", candidate_src))
    finally:
        if cleanup is not None:
            subprocess.run(
                ["git", "-C", str(repo), "worktree", "remove", "--force", str(cleanup)],
                check=False,
                capture_output=True,
            )
    print(report(samples))
    if not all(sample.completed for sample in samples):
        print("incomplete work detected", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
