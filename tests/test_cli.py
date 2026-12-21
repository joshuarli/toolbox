from __future__ import annotations

import contextlib
import io
import unittest
from unittest.mock import patch

from tool import cli
from tool.sd import preflight


def test_help_avoids_heavy_movie_and_sd_imports() -> None:
    import subprocess
    import sys

    heavy = (
        "tool.movies.encode",
        "tool.movies.movie_quality",
        "tool.movies.generate_movie_library",
        "tool.movies.verified_movie",
        "tool.movies.loudnorm",
        "tool.movies.merge_srt",
        "tool.movies.mkvtomp4",
        "tool.movies.prepare",
        "tool.movies.scan_encodes",
        "tool.sd.core",
        "tool.sd.macos",
        "tool.sd.preflight",
    )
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


def _preflight_info() -> preflight.PreflightInfo:
    return preflight.PreflightInfo(
        macos_version="26.5.2",
        macos_major=26,
        fio_path="/opt/homebrew/bin/fio",
        fio_version="fio-3.42",
    )


class CliTests(unittest.TestCase):
    def test_help_names_sd_subcommand(self) -> None:
        text = cli.build_parser().format_help()
        self.assertIn("sd", text)

    @patch("tool.sd.run", return_value=7)
    @patch("tool.sd.preflight.run_preflight", return_value=_preflight_info())
    def test_dispatches_sd(self, mock_preflight, run) -> None:
        self.assertEqual(cli.main(["sd", "disk7"]), 7)
        run.assert_called_once()
        mock_preflight.assert_called_once_with()
        args = run.call_args.args[0]
        self.assertEqual(args.disk, "disk7")
        self.assertEqual(args.seconds, 30)
        self.assertFalse(args.verify_only)
        self.assertEqual(args.preflight.fio_version, "fio-3.42")

    def test_sd_options_parse(self) -> None:
        args = cli.build_parser().parse_args(["sd", "--seconds", "60", "--verify-only", "/dev/disk7"])
        self.assertEqual(args.disk, "/dev/disk7")
        self.assertEqual(args.seconds, 60)
        self.assertTrue(args.verify_only)

    def test_sd_disk_defaults_to_interactive(self) -> None:
        args = cli.build_parser().parse_args(["sd"])
        self.assertIsNone(args.disk)

    @patch("tool.sd.run", return_value=0)
    @patch(
        "tool.sd.preflight.run_preflight",
        side_effect=preflight.PreflightError("old macOS"),
    )
    def test_preflight_failure_returns_2(self, _preflight_mock, _run) -> None:
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            self.assertEqual(cli.main(["sd", "disk7"]), 2)
        self.assertIn("ERROR", stderr.getvalue())

    @patch("tool.sd.run", side_effect=KeyboardInterrupt)
    @patch("tool.sd.preflight.run_preflight", return_value=_preflight_info())
    def test_keyboard_interrupt_returns_130(self, _preflight_mock, _run) -> None:
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            self.assertEqual(cli.main(["sd", "disk7"]), 130)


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
    examples = result.stdout.split("Examples:\n", 1)[1].split("\n\n", 1)[0].splitlines()
    assert examples == [f"  {command.example}" for command in commands]
    for command in commands:
        block = result.stdout.split(f"usage: {command.prog}", 1)[1].split("\n\nusage:", 1)[0]
        parser.parse_args(shlex.split(command.example)[1:])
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
    short = subprocess.run([executable, "-h"], capture_output=True, text=True, check=False)
    assert short.returncode == 0
    assert short.stdout == result.stdout
    assert not short.stderr
    bare = subprocess.run([executable], capture_output=True, text=True, check=False)
    assert bare.returncode == 0
    assert bare.stdout == result.stdout
    assert not bare.stderr
