from __future__ import annotations

import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE.parent / "helptexts.xsh"


def usage_of(text: str) -> str:
    return text.split("\n\n", 1)[0]


def main() -> int:
    disk = (HERE / "help/disk.txt").read_text()
    helps = {
        "info": (HERE / "help/info.txt").read_text(),
        "scan": (HERE / "help/scan.txt").read_text(),
        "bench": (HERE / "help/bench.txt").read_text(),
        "qualify": (HERE / "help/qualify.txt").read_text(),
        "shred": (HERE / "help/shred.txt").read_text(),
    }
    lines = [
        "##! Frozen CLI help and usage text, generated from fixtures/help by",
        "##! fixtures/gen_help.py. Regenerate after any wording change.",
        "",
        "## Full disk help output.",
        f"export const HELP_DISK: Str = {json.dumps(disk)}",
        "",
    ]
    for name, text in helps.items():
        lines.append(f"## Full {name} help output.")
        lines.append(f"export const HELP_{name.upper()}: Str = {json.dumps(text)}")
        lines.append("")
        lines.append(f"## Usage block for {name} errors.")
        lines.append(f"export const USAGE_{name.upper()}: Str = {json.dumps(usage_of(text))}")
        lines.append("")
    lines.append("## Usage block for disk-level errors.")
    lines.append(f"export const USAGE_DISK: Str = {json.dumps(usage_of(disk))}")
    lines.append("")
    lines.append("## Usage block for top-level unrecognized arguments.")
    lines.append('export const USAGE_TOP: Str = "usage: tool [-h] {disk,movies} ..."')
    lines.append("")
    OUT.write_text("\n".join(lines))
    print(f"wrote {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
