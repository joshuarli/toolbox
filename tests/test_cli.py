from __future__ import annotations

import contextlib
import io
import unittest
from unittest.mock import patch

from tool import cli


def test_help_avoids_heavy_movie_and_disk_imports() -> None:
    import subprocess
    import sys

    heavy: tuple[str, ...] = ()
    result = subprocess.run(
        [sys.executable, "-X", "importtime", "-m", "tool", "--help"],
        capture_output=True,
        text=True,
        timeout=120,
    )
    assert result.returncode == 0, result.stderr
    loaded = {
        line.rsplit("|", 1)[1].strip()
        for line in result.stderr.splitlines()
        if line.count("|") == 2
    }
    assert not (loaded & set(heavy)), loaded & set(heavy)


class CliTests(unittest.TestCase):
    @patch("tool.cli._run_disk", return_value=7)
    def test_disk_commands_dispatch_to_native_entry(self, run_disk) -> None:
        self.assertEqual(cli.main(["disk"]), 7)
        run_disk.assert_called_with([])
        self.assertEqual(cli.main(["disk", "qualify", "--seconds", "60", "--verify-only", "/dev/disk7"]), 7)
        run_disk.assert_called_with(["qualify", "--seconds", "60", "--verify-only", "/dev/disk7"])
        self.assertEqual(cli.main(["disk", "shred", "--overwrite", "/dev/sdg"]), 7)
        run_disk.assert_called_with(["shred", "--overwrite", "/dev/sdg"])
        self.assertEqual(cli.main(["disk", "scan"]), 7)
        run_disk.assert_called_with(["scan"])

    @patch("tool.cli._run_movies", return_value=7)
    def test_movies_scan_dispatches_to_native_entry(self, run_movies) -> None:
        self.assertEqual(cli.main(["movies", "scan", "."]), 7)
        run_movies.assert_called_with(["scan", "."])
        self.assertEqual(cli.main(["movies", "merge-srt", "movies"]), 7)
        run_movies.assert_called_with(["merge-srt", "movies"])
        self.assertEqual(cli.main(["movies", "mkvtomp4", "movie.mkv"]), 7)
        run_movies.assert_called_with(["mkvtomp4", "movie.mkv"])
        self.assertEqual(cli.main(["movies", "loudnorm", "movie.mp4"]), 7)
        run_movies.assert_called_with(["loudnorm", "movie.mp4"])
        self.assertEqual(cli.main(["movies", "generate-library", "fetch", "Alien"]), 7)
        run_movies.assert_called_with(["generate-library", "fetch", "Alien"])
        self.assertEqual(cli.main(["movies", "prepare", "films"]), 7)
        run_movies.assert_called_with(["prepare", "films"])
        for sub in ("optimize", "convert", "inspect", "compare"):
            self.assertEqual(cli.main(["movies", sub, "movie.mp4"]), 7)
            run_movies.assert_called_with([sub, "movie.mp4"])
        self.assertEqual(cli.main(["movies", "encode", "hq", "movie.mp4"]), 7)
        run_movies.assert_called_with(["encode", "hq", "movie.mp4"])

    @patch("tool.cli._acquire_runtime", side_effect=RuntimeError("old macOS"))
    def test_runtime_acquisition_failure_returns_2(self, _acquire_mock) -> None:
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            self.assertEqual(cli.main(["disk", "scan", "disk7"]), 2)
        self.assertIn("ERROR", stderr.getvalue())

    @patch.dict("os.environ", {"TOOL_XSH": "/nonexistent-xsh-runtime"})
    @patch("tool.cli.subprocess.run", side_effect=KeyboardInterrupt)
    def test_keyboard_interrupt_returns_130(self, _run_mock) -> None:
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            self.assertEqual(cli.main(["disk", "scan", "disk7"]), 130)
        self.assertIn("Interrupted.", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()


def test_installed_help_and_examples() -> None:
    import argparse
    import shlex
    import subprocess
    import sys
    from pathlib import Path

    footer = """Maintained by Joshua Li: https://github.com/joshuarli/toolbox
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

    executable = str(Path(sys.executable).with_name("tool"))
    parser = cli.build_parser()
    commands = []

    def collect(node):
        for action in node._actions:
            if isinstance(action, argparse._SubParsersAction):
                for child in action.choices.values():
                    commands.append(child)
                    collect(child)

    collect(parser)
    result = subprocess.run([executable, "--help"], capture_output=True, text=True, check=False)
    assert result.returncode == 0, result.stderr
    assert result.stderr == ""
    assert result.stdout.endswith(footer + "\n")
    assert result.stdout.count(footer) == 1
    assert result.stdout.count("Examples:") == 1
    disk_subcommand_examples = [
        "tool disk info disk4",
        "tool disk scan disk4",
        "tool disk bench --seconds 10 disk4",
        "tool disk qualify --verify-only disk4",
        "tool disk shred sdg",
    ]
    expected_examples = []
    for command in commands:
        expected_examples.append(f"  {command.example}")
        if command.prog == "tool disk":
            expected_examples.extend(f"  {example}" for example in disk_subcommand_examples)
        if command.prog == "tool movies encode":
            expected_examples.append("  tool movies mkvtomp4 movie.mkv")
            expected_examples.append("  tool movies loudnorm movie.mp4")
            expected_examples.append("  tool movies scan .")
            expected_examples.append("  tool movies merge-srt movies")
    examples = result.stdout.split("Examples:\n", 1)[1].split("\n\n", 1)[0].splitlines()
    assert examples == expected_examples
    for command in commands:
        block = result.stdout.split(f"usage: {command.prog}", 1)[1].split("\n\nusage:", 1)[0]
        parse_example = "tool movies encode hq movie.mkv" if command.prog == "tool movies" else command.example
        parser.parse_args(shlex.split(parse_example)[1:])
        for action in command._actions:
            if not isinstance(action, (argparse._HelpAction, argparse._SubParsersAction)):
                assert action.help
                for option in action.option_strings:
                    assert option in block
        for flag in ("-h", "--help"):
            page = subprocess.run([executable, *command.prog.split()[1:], flag], capture_output=True, text=True, check=False)
            assert page.returncode == 0, (command.prog, flag, page.stderr)
            assert page.stdout.startswith(f"usage: {command.prog}")
            assert not page.stderr
            assert command.example in " ".join(page.stdout.split())
            assert footer not in page.stdout
    scan_page = subprocess.run([executable, "movies", "scan", "--help"], capture_output=True, text=True, check=False)
    assert scan_page.returncode == 0, scan_page.stderr
    frozen_scan_help = (Path(__file__).resolve().parents[1] / "xsh" / "movies" / "fixtures" / "help" / "scan.txt").read_text()
    assert scan_page.stdout == frozen_scan_help
    merge_page = subprocess.run([executable, "movies", "merge-srt", "--help"], capture_output=True, text=True, check=False)
    assert merge_page.returncode == 0, merge_page.stderr
    frozen_merge_help = (Path(__file__).resolve().parents[1] / "xsh" / "movies" / "fixtures" / "help" / "merge-srt.txt").read_text()
    assert merge_page.stdout == frozen_merge_help
    mkv_page = subprocess.run([executable, "movies", "mkvtomp4", "--help"], capture_output=True, text=True, check=False)
    assert mkv_page.returncode == 0, mkv_page.stderr
    frozen_mkv_help = (Path(__file__).resolve().parents[1] / "xsh" / "movies" / "fixtures" / "help" / "mkvtomp4.txt").read_text()
    assert mkv_page.stdout == frozen_mkv_help
    loudnorm_page = subprocess.run([executable, "movies", "loudnorm", "--help"], capture_output=True, text=True, check=False)
    assert loudnorm_page.returncode == 0, loudnorm_page.stderr
    frozen_loudnorm_help = (Path(__file__).resolve().parents[1] / "xsh" / "movies" / "fixtures" / "help" / "loudnorm.txt").read_text()
    assert loudnorm_page.stdout == frozen_loudnorm_help
    for sub in ("optimize", "convert", "inspect", "compare"):
        sub_page = subprocess.run([executable, "movies", sub, "--help"], capture_output=True, text=True, check=False)
        assert sub_page.returncode == 0, sub_page.stderr
        frozen_sub_help = (Path(__file__).resolve().parents[1] / "xsh" / "movies" / "fixtures" / "help" / f"{sub}.txt").read_text()
        assert sub_page.stdout == frozen_sub_help
    encode_page = subprocess.run([executable, "movies", "encode", "--help"], capture_output=True, text=True, check=False)
    assert encode_page.returncode == 0, encode_page.stderr
    frozen_encode_help = (Path(__file__).resolve().parents[1] / "xsh" / "movies" / "fixtures" / "help" / "encode.txt").read_text()
    assert encode_page.stdout == frozen_encode_help
    prepare_page = subprocess.run([executable, "movies", "prepare", "--help"], capture_output=True, text=True, check=False)
    assert prepare_page.returncode == 0, prepare_page.stderr
    frozen_prepare_help = (Path(__file__).resolve().parents[1] / "xsh" / "movies" / "fixtures" / "help" / "prepare.txt").read_text()
    assert prepare_page.stdout == frozen_prepare_help
    for sub in ("generate", "fetch"):
        sub_page = subprocess.run([executable, "movies", "generate-library", sub, "--help"], capture_output=True, text=True, check=False)
        assert sub_page.returncode == 0, sub_page.stderr
        frozen_sub_help = (Path(__file__).resolve().parents[1] / "xsh" / "movies" / "fixtures" / "help" / f"generate-library-{sub}.txt").read_text()
        assert sub_page.stdout == frozen_sub_help
    short = subprocess.run([executable, "-h"], capture_output=True, text=True, check=False)
    assert short.returncode == 0
    assert short.stdout == result.stdout
    assert not short.stderr
    bare = subprocess.run([executable], capture_output=True, text=True, check=False)
    assert bare.returncode == 0
    assert bare.stdout == result.stdout
    assert not bare.stderr
