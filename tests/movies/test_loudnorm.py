import json
import math
import struct
import subprocess
import wave
from pathlib import Path

import pytest

from tool.movies import loudnorm, probe

from .conftest import ffmpeg_names


@pytest.mark.parametrize(
    "result",
    [
        subprocess.CompletedProcess([], 1, "", "ffmpeg could not decode audio"),
        subprocess.CompletedProcess([], 0, "", "no measurement JSON"),
        subprocess.CompletedProcess([], 0, "", '{"input_i": "-18.0"}'),
        subprocess.CompletedProcess([], 0, "", '{"input_i": "nan", "input_tp": "-10.0"}'),
    ],
)
def test_measure_gain_rejects_failed_or_invalid_measurement(monkeypatch, tmp_path: Path, result) -> None:
    monkeypatch.setattr(loudnorm.subprocess, "run", lambda *_args, **_kwargs: result)

    with pytest.raises(loudnorm.LoudnormMeasurementError):
        loudnorm.measure_gain(tmp_path / "source.mkv")


def test_measure_gain_reports_timeout(monkeypatch, tmp_path: Path) -> None:
    def timeout(cmd, **_kwargs):
        raise subprocess.TimeoutExpired(cmd, timeout=1)

    monkeypatch.setattr(loudnorm.subprocess, "run", timeout)

    with pytest.raises(loudnorm.LoudnormMeasurementError, match="timed out"):
        loudnorm.measure_gain(tmp_path / "source.mkv")


def test_measure_gain_returns_values_from_valid_json(monkeypatch, tmp_path: Path) -> None:
    measurement = json.dumps({"input_i": "-20.0", "input_tp": "-25.0"})
    result = subprocess.CompletedProcess([], 0, "", f"metadata\n{measurement}\n")
    monkeypatch.setattr(loudnorm.subprocess, "run", lambda *_args, **_kwargs: result)

    assert loudnorm.measure_gain(tmp_path / "source.mkv") == (4.0, -20.0, -25.0)


def test_measure_gain_attenuates_to_true_peak_ceiling(monkeypatch, tmp_path: Path) -> None:
    measurement = json.dumps({"input_i": "-20.0", "input_tp": "-2.0"})
    result = subprocess.CompletedProcess([], 0, "", f"metadata\n{measurement}\n")
    monkeypatch.setattr(loudnorm.subprocess, "run", lambda *_args, **_kwargs: result)

    gain, input_i, input_tp = loudnorm.measure_gain(tmp_path / "source.mkv")

    assert gain == 0.5
    assert input_i == -20.0
    assert input_tp == -2.0


def test_normalize_surfaces_measurement_failure_to_cli(monkeypatch, tmp_path: Path, capsys) -> None:
    source = tmp_path / "source.mkv"
    source.write_bytes(b"source")
    info = probe.ProbeInfo(streams=[], format=probe.ProbeFormat(duration=1.0))
    monkeypatch.setattr(loudnorm.probe, "ffprobe", lambda _source: info)
    result = subprocess.CompletedProcess([], 1, "", "ffmpeg could not decode audio")
    monkeypatch.setattr(loudnorm.subprocess, "run", lambda *_args, **_kwargs: result)

    with pytest.raises(SystemExit) as exc:
        loudnorm.normalize(source)

    assert exc.value.code != 0
    captured = capsys.readouterr()
    assert "loudness measurement failed" in str(exc.value)
    assert "Already at target loudness" not in captured.out


needs_loudnorm = pytest.mark.skipif(
    "loudnorm" not in ffmpeg_names("-filters") or "aac_at" not in ffmpeg_names("-encoders"),
    reason="loudnorm filter and aac_at encoder required",
)


@pytest.mark.skipif(
    "loudnorm" not in ffmpeg_names("-filters"),
    reason="loudnorm filter required",
)
def test_measure_gain_reads_a_generated_tone(tmp_path: Path) -> None:
    source = tmp_path / "tone.wav"
    sample_rate = 44100
    samples = (
        round(4095 * math.sin(math.tau * 1000 * index / sample_rate))
        for index in range(sample_rate)
    )
    with wave.open(str(source), "wb") as tone:
        tone.setnchannels(1)
        tone.setsampwidth(2)
        tone.setframerate(sample_rate)
        tone.writeframes(b"".join(struct.pack("<h", sample) for sample in samples))

    gain, integrated, peak = loudnorm.measure_gain(source)

    assert gain == pytest.approx(5.05, abs=0.15)
    assert integrated == pytest.approx(-21.05, abs=0.15)
    assert peak == pytest.approx(-18.06, abs=0.15)


@needs_loudnorm
def test_normalize_quiet_source_reaches_target(tmp_path: Path) -> None:
    src = tmp_path / "quiet.mka"
    subprocess.run(
        [
            "ffmpeg",
            "-nostdin",
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=1000:duration=5",
            "-af",
            "volume=0.01",
            "-c:a",
            "aac",
            "-f",
            "matroska",
            str(src),
        ],
        check=True,
    )

    loudnorm.normalize(src)

    dst = tmp_path / "quiet-loudnorm.mka"
    assert dst.exists()
    _, input_i, _ = loudnorm.measure_gain(dst)
    assert abs(input_i - loudnorm.LOUDNORM_I) < 1.0


def test_normalize_quiet_source_is_encoded_not_skipped(monkeypatch, tmp_path: Path, capsys) -> None:
    src = tmp_path / "quiet.mka"
    src.write_bytes(b"source")
    info = probe.ProbeInfo(streams=[], format=probe.ProbeFormat(duration=5.0))
    monkeypatch.setattr(loudnorm.probe, "ffprobe", lambda _source: info)
    monkeypatch.setattr(loudnorm, "measure_gain", lambda _source: (45.05, -61.05, -58.0))

    def fake_run(cmd: list[str], duration: float):
        Path(cmd[-1]).write_bytes(b"encoded")
        assert "volume=45.05dB" in ",".join(cmd)
        return True, ""

    monkeypatch.setattr(loudnorm, "_run", fake_run)

    loudnorm.normalize(src)

    assert "Already at target loudness" not in capsys.readouterr().out
    assert (tmp_path / "quiet-loudnorm.mka").exists()


@pytest.mark.parametrize("codec", ["av1", "vp9"])
def test_refuses_video_avfoundation_cannot_decode(monkeypatch, tmp_path: Path, codec: str) -> None:
    src = tmp_path / "clip.mkv"
    src.write_bytes(b"source")
    video = probe.ProbeStream(codec_type="video", codec_name=codec, pix_fmt="yuv420p")
    info = probe.ProbeInfo(streams=[video], format=probe.ProbeFormat(duration=5.0))
    monkeypatch.setattr(loudnorm.probe, "ffprobe", lambda _source: info)
    monkeypatch.setattr(loudnorm, "measure_gain", lambda _source: pytest.fail("measured an unplayable video"))

    with pytest.raises(SystemExit) as error:
        loudnorm.normalize(src)

    assert codec in str(error.value)
    assert not (tmp_path / "clip-loudnorm.mkv").exists()


def test_accepts_video_avfoundation_can_decode(monkeypatch, tmp_path: Path, capsys) -> None:
    src = tmp_path / "clip.mp4"
    src.write_bytes(b"source")
    video = probe.ProbeStream(codec_type="video", codec_name="hevc", pix_fmt="yuv420p")
    info = probe.ProbeInfo(streams=[video], format=probe.ProbeFormat(duration=5.0))
    monkeypatch.setattr(loudnorm.probe, "ffprobe", lambda _source: info)
    monkeypatch.setattr(loudnorm, "measure_gain", lambda _source: (0.0, -16.0, -2.0))

    loudnorm.normalize(src)

    assert "Already at target loudness" in capsys.readouterr().out


def test_failed_encode_leaves_concurrent_output_alone(monkeypatch, tmp_path: Path) -> None:
    src = tmp_path / "loud.mp4"
    src.write_bytes(b"source")
    dst = tmp_path / "loud-loudnorm.mp4"
    info = probe.ProbeInfo(streams=[], format=probe.ProbeFormat(duration=5.0))
    monkeypatch.setattr(loudnorm.probe, "ffprobe", lambda _source: info)
    monkeypatch.setattr(loudnorm, "measure_gain", lambda _source: (4.0, -20.0, -2.0))

    def fake_run(cmd: list[str], duration: float):
        dst.write_bytes(b"concurrent winner")
        return False, "boom"

    monkeypatch.setattr(loudnorm, "_run", fake_run)

    with pytest.raises(SystemExit):
        loudnorm.normalize(src)

    assert dst.read_bytes() == b"concurrent winner"
