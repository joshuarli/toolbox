import subprocess
from pathlib import Path

import pytest

from tool.movies.crop import CropRect, detect_crop, parse_cropdetect, select_crop

from .conftest import ffmpeg_names


def _has_lavfi() -> bool:
    try:
        proc = subprocess.run(["ffmpeg", "-hide_banner", "-demuxers"], capture_output=True, text=True, timeout=30)
    except Exception:
        return False
    return proc.returncode == 0 and " lavfi " in f" {proc.stdout} "


def test_parse_cropdetect_extracts_all_rectangles() -> None:
    stderr = """
[Parsed_cropdetect_0 @ 0x1] x1:40 x2:679 y1:60 y2:419 w:640 h:360 x:40 y:60 pts:0 t:0.0 crop=640:360:40:60
[Parsed_cropdetect_0 @ 0x1] x1:40 x2:679 y1:60 y2:419 w:640 h:360 x:40 y:60 pts:1 t:0.1 crop=640:360:40:60
"""

    assert parse_cropdetect(stderr) == [
        CropRect(width=640, height=360, x=40, y=60),
        CropRect(width=640, height=360, x=40, y=60),
    ]


def test_select_crop_accepts_strong_consensus() -> None:
    crop = CropRect(width=640, height=360, x=40, y=60)
    noise = CropRect(width=638, height=358, x=42, y=60)

    assert select_crop([crop] * 8 + [noise], 720, 480) == crop


def test_select_crop_rejects_ambiguous_geometry() -> None:
    crop = CropRect(width=640, height=360, x=40, y=60)
    alternate = CropRect(width=720, height=360, x=0, y=60)

    assert select_crop([crop] * 6 + [alternate] * 3, 720, 480) is None


def test_select_crop_treats_full_frame_as_no_crop() -> None:
    full = CropRect(width=720, height=480, x=0, y=0)

    assert select_crop([full] * 9, 720, 480) is None


def test_select_crop_rejects_out_of_bounds_geometry() -> None:
    invalid = CropRect(width=700, height=470, x=40, y=20)

    assert select_crop([invalid] * 9, 720, 480) is None


def test_select_crop_vetoes_modal_crop_contradicted_by_full_frame_observations() -> None:
    crop = CropRect(width=320, height=120, x=0, y=30)
    full = CropRect(width=320, height=180, x=0, y=0)

    assert select_crop([crop] * 30 + [full] * 6, 320, 180) is None


def test_select_crop_widens_modal_crop_to_cover_larger_observations() -> None:
    crop = CropRect(width=320, height=120, x=0, y=30)
    expanded = CropRect(width=320, height=150, x=0, y=15)

    assert select_crop([crop] * 30 + [expanded] * 6, 320, 180) == CropRect(width=320, height=150, x=0, y=15)


def test_select_crop_keeps_modal_crop_when_expansion_is_isolated() -> None:
    crop = CropRect(width=640, height=360, x=40, y=60)
    outlier = CropRect(width=640, height=400, x=40, y=40)

    assert select_crop([crop] * 18 + [outlier], 720, 480) == crop


@pytest.mark.skipif(not _has_lavfi() or "libx264" not in ffmpeg_names("-encoders"), reason="lavfi demuxer and libx264 encoder required")
def test_detect_crop_keeps_expanded_scenes_in_mixed_aspect_video(tmp_path: Path) -> None:
    path = tmp_path / "mixed-aspect.mp4"
    subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=duration=8:size=640x360:rate=24,pad=w=640:h=480:x=0:y=60:color=black",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=duration=4:size=640x480:rate=24",
            "-filter_complex",
            "[0:v][1:v]concat=n=2:v=1[v]",
            "-map",
            "[v]",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            str(path),
        ],
        check=True,
    )

    assert detect_crop(path, 12.0, 640, 480, samples=12, frames_per_sample=3) is None


@pytest.mark.skipif(not _has_lavfi() or "libx264" not in ffmpeg_names("-encoders"), reason="lavfi demuxer and libx264 encoder required")
def test_detect_crop_finds_fixed_black_borders(tmp_path: Path) -> None:
    path = tmp_path / "bordered.mp4"
    subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=duration=1:size=640x360:rate=24",
            "-vf",
            "pad=720:480:(ow-iw)/2:(oh-ih)/2:black",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            str(path),
        ],
        check=True,
    )

    assert detect_crop(path, 1.0, 720, 480, samples=3, frames_per_sample=2) == CropRect(
        width=640,
        height=360,
        x=40,
        y=60,
    )
