from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(HERE))

from tool.disk import core  # noqa: E402


def check_entry_cases(manifest: dict[str, object], xsh: str) -> list[str]:
    failures: list[str] = []
    entry = ROOT / "xsh" / "disk" / "disk.xsh"
    for case in manifest["cases"]:  # type: ignore[index]
        name = str(case["name"])
        fixture = HERE / str(case["fixture"])
        argv = [xsh, str(entry), "--", str(case["kind"]), "--fixture", str(fixture), *case["args"]]  # type: ignore[arg-type]
        proc = subprocess.run(argv, capture_output=True, text=True, timeout=60)
        problems = []
        if proc.stdout != case["expected_stdout"]:
            problems.append(f"stdout mismatch:\nexpected={case['expected_stdout']!r}\nactual={proc.stdout!r}")
        if proc.stderr != case["expected_stderr"]:
            problems.append(f"stderr mismatch:\nexpected={case['expected_stderr']!r}\nactual={proc.stderr!r}")
        if proc.returncode != case["expected_exit"]:
            problems.append(f"exit mismatch: expected={case['expected_exit']} actual={proc.returncode}")
        if problems:
            failures.append(f"{name}: " + "; ".join(problems))
        else:
            print(f"PASS {name}")
    return failures


def check_fio_cases(manifest: dict[str, object]) -> list[str]:
    import generate as gen

    failures: list[str] = []
    current = {c["name"]: c for c in gen.build_fio_cases()}
    for frozen in manifest["fio_cases"]:  # type: ignore[union-attr]
        name = str(frozen["name"])
        if current.get(name) != frozen:
            failures.append(f"fio/{name}: frozen oracle drift")
        else:
            print(f"PASS fio/{name}")
    return failures


def check_report_case(manifest: dict[str, object]) -> list[str]:
    import generate as gen

    frozen = manifest["report_case"]
    current = gen.build_report_case()
    if current != frozen:
        return [f"report-shape: frozen oracle drift: {current!r} != {frozen!r}"]
    print("PASS report/report-shape")
    return []


def check_help_cases(manifest: dict[str, object]) -> list[str]:
    failures: list[str] = []
    files = manifest["help_case"]["files"]  # type: ignore[index]
    wanted = {
        "tool": ["--help"],
        "disk": ["disk", "--help"],
        "info": ["disk", "info", "--help"],
        "scan": ["disk", "scan", "--help"],
        "bench": ["disk", "bench", "--help"],
        "qualify": ["disk", "qualify", "--help"],
        "shred": ["disk", "shred", "--help"],
    }
    for name, rel in files.items():  # type: ignore[union-attr]
        frozen = (HERE / str(rel)).read_text()
        proc = subprocess.run(
            ["uv", "run", "tool", *wanted[str(name)]],
            cwd=ROOT, capture_output=True, text=True, timeout=120,
        )
        if proc.stdout != frozen or proc.returncode != 0:
            failures.append(f"help/{name}: frozen help drift")
        else:
            print(f"PASS help/{name}")
    return failures


def main() -> int:
    manifest = json.loads((HERE / "manifest.json").read_text())
    xsh = os.environ.get("XSH") or shutil.which("xsh") or ""
    failures: list[str] = []
    if not xsh:
        failures.append("no xsh runtime: set XSH or run via make disk-contract")
    else:
        failures += check_entry_cases(manifest, xsh)
    failures += check_fio_cases(manifest)
    failures += check_report_case(manifest)
    failures += check_help_cases(manifest)
    for failure in failures:
        print(f"FAIL {failure}", file=sys.stderr)
    if failures:
        print(f"{len(failures)} contract case(s) failed", file=sys.stderr)
        return 1
    print("all disk contract cases passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
