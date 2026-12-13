import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bench"))

from cli_startup import completed_work, median, report, tool_cli_cumulative_ms


def test_completed_work_checks_exit_and_marker() -> None:
    ok = subprocess.CompletedProcess([], 0, "Focused personal command-line tools.\n", "")
    assert completed_work(ok)
    assert not completed_work(subprocess.CompletedProcess([], 1, "Focused personal command-line tools.\n", ""))
    assert not completed_work(subprocess.CompletedProcess([], 0, "usage: tool\n", ""))


def test_tool_cli_cumulative_ms_reads_importtime() -> None:
    stderr = "import time:      1234 |      56789 | tool.cli\nimport time: 1 | 2 | other\n"
    assert tool_cli_cumulative_ms(stderr) == 56.789
    assert tool_cli_cumulative_ms("nothing here\n") is None


def test_report_gives_median_ratio() -> None:
    from cli_startup import Sample

    samples = [
        Sample("baseline", 0.50, 450.0, True),
        Sample("candidate", 0.25, 40.0, True),
        Sample("baseline", 0.52, 460.0, True),
        Sample("candidate", 0.26, 41.0, True),
    ]
    text = report(samples)
    assert "ratio=0.50x" in text
    assert median([0.50, 0.52]) == 0.51
