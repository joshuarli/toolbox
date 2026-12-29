import argparse
import os
from pathlib import Path
from unittest.mock import patch

import pytest

from tool.disk import core, shred_worker


def test_zero_pass_overwrites_and_verifies_the_capacity_tail(tmp_path: Path) -> None:
    disk_image = tmp_path / "disk.img"
    size = shred_worker.CHUNK_BYTES + 512
    disk_image.write_bytes(b"\xa5" * size)
    descriptor = os.open(disk_image, os.O_RDWR)
    try:
        written = shred_worker._run_pass(
            descriptor,
            total_bytes=size,
            block_size=512,
            label="zero pass",
            revalidate=lambda: None,
            verify=False,
        )
        verified = shred_worker._run_pass(
            descriptor,
            total_bytes=size,
            block_size=512,
            label="zero verification",
            revalidate=lambda: None,
            verify=True,
        )
    finally:
        os.close(descriptor)
    assert written.count == 0
    assert verified.count == 0
    assert disk_image.read_bytes() == bytes(size)


def test_zero_verification_reports_nonzero_bytes(tmp_path: Path) -> None:
    disk_image = tmp_path / "disk.img"
    disk_image.write_bytes(bytes(4096))
    descriptor = os.open(disk_image, os.O_RDWR)
    try:
        os.pwrite(descriptor, b"\x01", 1024)
        verified = shred_worker._run_pass(
            descriptor,
            total_bytes=4096,
            block_size=512,
            label="zero verification",
            revalidate=lambda: None,
            verify=True,
        )
    finally:
        os.close(descriptor)
    assert verified.count == 1


@pytest.mark.parametrize("mode", ["multi_pass", "crypto_erase"])
def test_unimplemented_modes_refuse_before_disk_selection(mode: str) -> None:
    args = argparse.Namespace(multi_pass=mode == "multi_pass", crypto_erase=mode == "crypto_erase")

    with (
        patch.object(core, "preflight") as preflight,
        patch.object(core, "select_targets") as select_targets,
        pytest.raises(core.DiskError, match="not implemented"),
    ):
        core.shred(args)

    preflight.check_platform.assert_called_once_with()
    select_targets.assert_not_called()
