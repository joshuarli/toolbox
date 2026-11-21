import json
import subprocess
import sys
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from tool.music.transcode import (
    _BITRATE,
    AAC_EXT,
    TranscodePlan,
    main,
    probe_audio,
    probe_codec,
    remux_extension,
    transcode,
    transcode_destination,
    transcode_to_aac,
)


def _interrupt_after_writing(cmd, **_kwargs):
    Path(cmd[-1]).write_bytes(b"partial")
    raise subprocess.CalledProcessError(1, cmd)


def _write_staged_output(cmd, **_kwargs):
    Path(cmd[-1]).write_bytes(b"staged output")
    return MagicMock()


class TestProbeAudio:
    def test_returns_info(self):
        stdout = json.dumps({"streams": [{"codec_name": "flac", "channels": 2, "sample_rate": "44100"}]})
        with patch("subprocess.run") as mock_run:
            mock_result = MagicMock()
            mock_result.stdout = stdout
            mock_run.return_value = mock_result

            info = probe_audio("test.flac")
            assert info is not None
            assert info["codec_name"] == "flac"
            assert info["channels"] == 2

    def test_returns_none_on_empty_streams(self):
        stdout = json.dumps({"streams": []})
        with patch("subprocess.run") as mock_run:
            mock_result = MagicMock()
            mock_result.stdout = stdout
            mock_run.return_value = mock_result

            info = probe_audio("test.flac")
            assert info is None

    def test_returns_none_on_error(self):
        with patch("subprocess.run", side_effect=OSError):
            info = probe_audio("test.flac")
            assert info is None

    def test_returns_none_on_nonzero_returncode(self):
        with patch("subprocess.run", side_effect=Exception):
            info = probe_audio("test.flac")
            assert info is None


class TestProbeCodec:
    def test_delegates_to_probe_audio(self):
        with patch("tool.music.transcode.probe_audio") as mock_probe:
            mock_probe.return_value = {"codec_name": "opus", "channels": 2}
            assert probe_codec("test.opus") == "opus"

    def test_returns_none_when_probe_fails(self):
        with patch("tool.music.transcode.probe_audio", return_value=None):
            assert probe_codec("test.bin") is None

    def test_returns_none_when_codec_missing(self):
        with patch("tool.music.transcode.probe_audio", return_value={"channels": 2}):
            assert probe_codec("test.flac") is None


class TestTranscodeToAac:
    def test_transcodes_with_derived_dst(self, tmp_path):
        src = tmp_path / "song.flac"
        with patch("subprocess.run", side_effect=_write_staged_output) as mock_run:
            result = transcode_to_aac(str(src))
        assert result == str(tmp_path / f"song{AAC_EXT}")
        assert Path(result).read_bytes() == b"staged output"
        cmd = mock_run.call_args[0][0]
        assert "-n" in cmd
        assert "-y" not in cmd
        assert "-b:a" in cmd
        assert _BITRATE in cmd
        assert "-map_metadata" in cmd
        assert "-c:a" in cmd
        assert cmd[-1] != result
        assert Path(cmd[-1]).parent == tmp_path
        assert Path(cmd[-1]).suffix == AAC_EXT

    def test_transcodes_with_explicit_dst(self, tmp_path):
        src = tmp_path / "input.webm"
        dst = tmp_path / "output.m4a"
        with patch("subprocess.run", side_effect=_write_staged_output) as mock_run:
            result = transcode_to_aac(str(src), dst=str(dst))
        assert result == str(dst)
        assert dst.read_bytes() == b"staged output"
        cmd = mock_run.call_args[0][0]
        assert cmd[-1] != str(dst)
        assert Path(cmd[-1]).parent == tmp_path
        assert Path(cmd[-1]).suffix == ".m4a"

    def test_overwrite_is_explicit(self, tmp_path):
        dst = tmp_path / "output.m4a"
        with patch("subprocess.run", side_effect=_write_staged_output) as mock_run:
            result = transcode_to_aac(str(tmp_path / "input.flac"), dst=str(dst), overwrite=True)
        assert result == str(dst)
        assert dst.read_bytes() == b"staged output"
        cmd = mock_run.call_args.args[0]
        assert "-y" in cmd
        assert "-n" not in cmd

    def test_existing_output_is_preserved(self, flac_file, tmp_path):
        dst = tmp_path / "existing.m4a"
        original = b"existing output"
        dst.write_bytes(original)
        assert transcode_to_aac(flac_file, dst=str(dst)) is None
        assert dst.read_bytes() == original

    def test_dangling_symlink_output_is_refused(self, flac_file, tmp_path):
        target = tmp_path / "target.m4a"
        dst = tmp_path / "output.m4a"
        dst.symlink_to(target)
        assert transcode_to_aac(flac_file, dst=str(dst)) is None
        assert dst.is_symlink()
        assert not target.exists()

    def test_returns_none_on_ffmpeg_failure(self):
        import subprocess

        with patch("subprocess.run", side_effect=subprocess.CalledProcessError(1, "ffmpeg")):
            result = transcode_to_aac("input.flac")
            assert result is None


class TestInterruptedTranscode:
    def test_output_created_during_conversion_is_not_clobbered(self, flac_file, tmp_path):
        dst = tmp_path / "out.m4a"

        def compete(cmd, **_kwargs):
            Path(cmd[-1]).write_bytes(b"staged output")
            dst.write_bytes(b"competitor")
            return MagicMock()

        with patch("subprocess.run", side_effect=compete):
            assert transcode_to_aac(flac_file, dst=str(dst)) is None

        assert dst.read_bytes() == b"competitor"
        assert sorted(p.name for p in tmp_path.iterdir()) == ["out.m4a", "test.flac"]

    def test_failed_encode_leaves_no_output(self, flac_file, tmp_path):
        dst = tmp_path / "out.m4a"

        with patch("subprocess.run", side_effect=_interrupt_after_writing):
            assert transcode_to_aac(flac_file, dst=str(dst)) is None

        assert not dst.exists()
        assert sorted(p.name for p in tmp_path.iterdir()) == ["test.flac"]

    def test_failed_overwrite_preserves_existing_output(self, flac_file, tmp_path):
        dst = tmp_path / "out.m4a"
        dst.write_bytes(b"original")

        with patch("subprocess.run", side_effect=_interrupt_after_writing):
            assert transcode_to_aac(flac_file, dst=str(dst), overwrite=True) is None

        assert dst.read_bytes() == b"original"
        assert sorted(p.name for p in tmp_path.iterdir()) == ["out.m4a", "test.flac"]

    def test_failed_remux_leaves_no_output(self, tmp_path):
        src = tmp_path / "song.webm"
        src.touch()
        dst = tmp_path / "song.opus"

        with (
            patch("tool.music.transcode.plan_transcode", return_value=TranscodePlan(str(dst), copy=True)),
            patch("subprocess.run", side_effect=_interrupt_after_writing),
        ):
            assert transcode(str(src)) is None

        assert not dst.exists()
        assert sorted(p.name for p in tmp_path.iterdir()) == ["song.webm"]


class TestRemuxExtension:
    def test_opus_in_webm_remuxes_to_ogg_opus(self):
        with (
            patch("tool.music.transcode.is_writable", return_value=False),
            patch("tool.music.transcode.probe_codec", return_value="opus"),
        ):
            assert remux_extension("song.webm") == ".opus"

    def test_vorbis_in_webm_remuxes_to_ogg_vorbis(self):
        with (
            patch("tool.music.transcode.is_writable", return_value=False),
            patch("tool.music.transcode.probe_codec", return_value="vorbis"),
        ):
            assert remux_extension("song.webm") == ".ogg"

    def test_taggable_source_needs_no_remux(self):
        with patch("tool.music.transcode.is_writable", return_value=True):
            assert remux_extension("song.flac") is None

    def test_unmapped_codec_needs_encoding(self):
        with (
            patch("tool.music.transcode.is_writable", return_value=False),
            patch("tool.music.transcode.probe_codec", return_value="pcm_s16le"),
        ):
            assert remux_extension("song.wav") is None

    def test_destination_uses_remux_extension(self):
        with (
            patch("tool.music.transcode.is_writable", return_value=False),
            patch("tool.music.transcode.probe_codec", return_value="opus"),
        ):
            assert transcode_destination("music/song.webm") == "music/song.opus"

    def test_destination_for_taggable_source_is_the_source(self):
        with patch("tool.music.transcode.is_writable", return_value=True):
            assert transcode_destination("music/song.flac") == "music/song.flac"

    def test_destination_falls_back_to_aac(self):
        with (
            patch("tool.music.transcode.is_writable", return_value=False),
            patch("tool.music.transcode.probe_codec", return_value="pcm_s16le"),
        ):
            assert transcode_destination("music/song.wav") == "music/song.m4a"


class TestTranscodeDispatch:
    def test_remuxes_taggable_codec_from_foreign_container(self):
        with (
            patch("tool.music.transcode.is_writable", return_value=False),
            patch("tool.music.transcode.remux_extension", return_value=".opus"),
            patch("tool.music.transcode._remux", return_value="song.opus") as remux,
            patch("tool.music.transcode.transcode_to_aac") as encode,
        ):
            assert transcode("song.webm") == "song.opus"
        remux.assert_called_once_with("song.webm", ".opus", "song.opus", overwrite=False)
        encode.assert_not_called()

    def test_explicit_m4a_destination_forces_encoding(self):
        with (
            patch("tool.music.transcode.remux_extension", return_value=".opus"),
            patch("tool.music.transcode._remux") as remux,
            patch("tool.music.transcode.transcode_to_aac", return_value="out.m4a") as encode,
        ):
            assert transcode("song.webm", dst="out.m4a") == "out.m4a"
        encode.assert_called_once_with("song.webm", dst="out.m4a", overwrite=False)
        remux.assert_not_called()

    def test_taggable_source_is_left_alone(self):
        with (
            patch("tool.music.transcode.is_writable", return_value=True),
            patch("tool.music.transcode._remux") as remux,
            patch("tool.music.transcode.transcode_to_aac") as encode,
        ):
            assert transcode("song.flac") == "song.flac"
        remux.assert_not_called()
        encode.assert_not_called()

    def test_encode_flag_forces_aac(self):
        with (
            patch("tool.music.transcode.is_writable", return_value=True),
            patch("tool.music.transcode.transcode_to_aac", return_value="song.m4a") as encode,
        ):
            assert transcode("song.flac", encode=True) == "song.m4a"
        encode.assert_called_once_with("song.flac", dst=None, overwrite=False)

    def test_remux_copies_audio_and_metadata(self, tmp_path):
        src = tmp_path / "song.webm"
        with (
            patch("tool.music.transcode.remux_extension", return_value=".opus"),
            patch("subprocess.run", side_effect=_write_staged_output) as mock_run,
        ):
            assert transcode(str(src)) == str(tmp_path / "song.opus")
        assert (tmp_path / "song.opus").read_bytes() == b"staged output"
        cmd = mock_run.call_args.args[0]
        assert "-c:a" in cmd
        assert "copy" in cmd
        assert "-vn" in cmd
        assert "-map_metadata" in cmd
        assert cmd[-1] != str(tmp_path / "song.opus")
        assert Path(cmd[-1]).parent == tmp_path
        assert Path(cmd[-1]).suffix == ".opus"


class TestMain:
    def test_prints_help(self, capsys):
        with (
            patch.object(sys, "argv", ["transcode", "--help"]),
            pytest.raises(SystemExit) as exc,
        ):
            main()
        assert exc.value.code == 0
        captured = capsys.readouterr()
        assert "usage" in captured.out

    def test_exits_on_no_audio_stream(self):
        with (
            patch.object(sys, "argv", ["transcode", "test.bin"]),
            patch("tool.music.transcode.probe_audio", return_value=None),
            pytest.raises(SystemExit) as exc,
        ):
            main()
        assert exc.value.code == 1

    def test_success_path(self, capsys):
        with (
            patch.object(sys, "argv", ["transcode", "song.flac"]),
            patch("tool.music.transcode.probe_audio") as mock_probe,
            patch("tool.music.transcode.transcode") as mock_xcode,
        ):
            mock_probe.return_value = {"codec_name": "flac", "channels": 2}
            mock_xcode.return_value = "song.m4a"
            main()
        # No sys.exit on success
        captured = capsys.readouterr()
        assert "Source:" in captured.out
        assert "Wrote:" in captured.out

    def test_exits_on_transcode_failure(self):
        with (
            patch.object(sys, "argv", ["transcode", "song.flac"]),
            patch("tool.music.transcode.probe_audio", return_value={"codec_name": "flac", "channels": 2}),
            patch("tool.music.transcode.transcode", return_value=None),
            pytest.raises(SystemExit) as exc,
        ):
            main()
        assert exc.value.code == 1

    def test_channel_labels(self, capsys):
        cases = [
            (1, "mono"),
            (2, "stereo"),
            (6, "5.1"),
            (8, "7.1"),
            (4, "4ch"),
        ]
        for channels, label in cases:
            with (
                patch.object(sys, "argv", ["transcode", "song.flac"]),
                patch("tool.music.transcode.probe_audio") as mock_probe,
                patch("tool.music.transcode.transcode") as mock_xcode,
            ):
                mock_probe.return_value = {"codec_name": "flac", "channels": channels}
                mock_xcode.return_value = "song.m4a"
                main()
            captured = capsys.readouterr()
            assert f", {label}" in captured.out

    def test_channels_none(self, capsys):
        with (
            patch.object(sys, "argv", ["transcode", "song.flac"]),
            patch("tool.music.transcode.probe_audio") as mock_probe,
            patch("tool.music.transcode.transcode") as mock_xcode,
        ):
            mock_probe.return_value = {"codec_name": "flac"}
            mock_xcode.return_value = "song.m4a"
            main()
        captured = capsys.readouterr()
        assert ", ?" in captured.out

    def test_custom_output_path(self, capsys):
        with (
            patch.object(sys, "argv", ["transcode", "song.flac", "-o", "custom.m4a"]),
            patch("tool.music.transcode.probe_audio") as mock_probe,
            patch("tool.music.transcode.transcode") as mock_xcode,
        ):
            mock_probe.return_value = {"codec_name": "flac", "channels": 2}
            mock_xcode.return_value = "custom.m4a"
            main()
        mock_xcode.assert_called_once_with("song.flac", dst="custom.m4a", overwrite=False, encode=False)

    def test_already_taggable_source_is_skipped(self, capsys):
        with (
            patch.object(sys, "argv", ["transcode", "song.flac"]),
            patch("tool.music.transcode.probe_audio", return_value={"codec_name": "flac", "channels": 2}),
            patch("tool.music.transcode.is_writable", return_value=True),
            patch("tool.music.transcode.transcode") as mock_xcode,
        ):
            main()
        assert "already taggable, left alone" in capsys.readouterr().out
        mock_xcode.assert_not_called()

    def test_overwrite_option(self):
        with (
            patch.object(sys, "argv", ["transcode", "song.flac", "--overwrite"]),
            patch("tool.music.transcode.probe_audio", return_value={"codec_name": "flac", "channels": 2}),
            patch("tool.music.transcode.transcode", return_value="song.m4a") as mock_xcode,
        ):
            main()
        mock_xcode.assert_called_once_with("song.flac", dst=None, overwrite=True, encode=False)


class TestStagedPublication:
    def test_publishes_without_hard_links(self, tmp_path):
        dst = tmp_path / "output.m4a"
        with (
            patch("subprocess.run", side_effect=_write_staged_output),
            patch("tool.music.transcode.os.link", side_effect=PermissionError("no hard links")),
        ):
            result = transcode_to_aac(str(tmp_path / "input.flac"), dst=str(dst))
        assert result == str(dst)
        assert dst.read_bytes() == b"staged output"
        assert sorted(p.name for p in tmp_path.iterdir()) == ["output.m4a"]

    def test_interrupted_conversion_leaves_no_staged_file(self, tmp_path):
        def interrupt(cmd, **_kwargs):
            Path(cmd[-1]).write_bytes(b"partial")
            raise KeyboardInterrupt

        with patch("subprocess.run", side_effect=interrupt), pytest.raises(KeyboardInterrupt):
            transcode_to_aac(str(tmp_path / "input.flac"), dst=str(tmp_path / "output.m4a"))
        assert list(tmp_path.iterdir()) == []
