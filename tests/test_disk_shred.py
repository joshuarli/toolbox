import argparse
import itertools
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


@pytest.mark.parametrize(("flags", "modes"), [
    ([], ["naive"]),
    (["--naive"], ["naive"]),
    (["--ata"], ["probe", "erase"]),
    (["--overwrite"], ["overwrite"]),
])
@pytest.mark.parametrize("status", [0, 2])
def test_shred_requires_confirmation_and_unmount(
    flags: list[str], modes: list[str], status: int, capsys: pytest.CaptureFixture[str],
) -> None:
    from tool import cli

    with (
        patch.object(core.preflight, "check_platform"),
        patch.object(core, "select_targets") as select,
        patch.object(core, "print_disk"),
        patch.object(core, "confirm_shred_target") as confirm,
        patch.object(core, "revalidate_erasable"),
        patch.object(core, "revalidate_unmounted") as unmounted,
        patch.object(core, "backend") as backend,
    ):
        target = select.return_value
        target.info.identifier = "sdg"
        select.return_value = [target]
        backend.run_privileged.side_effect = [0] * (len(modes) - 1) + [status]
        assert cli.main(["disk", "shred", *flags, "/dev/sdg"]) == (1 if status else 0)
        if status:
            assert capsys.readouterr().err.strip() == "sdg remains unmounted (exit status 2)."
        confirm.assert_called_once_with("sdg")
        backend.unmount_disk.assert_called_once_with(target.info.device_node)
        unmounted.assert_called_once_with(target)
        assert [call.args[0][-1] for call in backend.run_privileged.call_args_list] == modes


def test_naive_ranges_cover_maps_and_partition_edges_and_scatter_across_disk() -> None:
    mib = core.MIB
    size = 1024 * mib
    with patch.object(shred_worker.secrets, "randbelow", return_value=0):
        ranges = shred_worker._naive_ranges(size, 4096, [(100 * mib, 200 * mib)])
    assert ranges[0][0] == 0
    assert ranges[0][1] >= 8 * mib
    assert ranges[-1][0] <= size - 8 * mib
    assert ranges[-1][1] == size
    assert (100 * mib, 102 * mib) in ranges
    assert any(start <= 298 * mib and end >= 300 * mib for start, end in ranges)
    assert all(start % 4096 == end % 4096 == 0 for start, end in ranges)
    assert all(left[1] < right[0] for left, right in itertools.pairwise(ranges))
    assert sum(end - start for start, end in ranges) <= 84 * mib
    for region in range(256):
        assert any(start <= region * 4 * mib < end for start, end in ranges)


@pytest.mark.parametrize("partition", [(-512, 512), (1, 512), (512, 0), (512, 4096)])
def test_naive_rejects_invalid_partition_before_writing(partition: tuple[int, int]) -> None:
    with pytest.raises(core.SafetyError):
        shred_worker._naive_ranges(4096, 512, [partition])


@pytest.mark.parametrize("flush_error", [False, True])
def test_naive_random_writes_and_flush(tmp_path: Path, flush_error: bool, capsys: pytest.CaptureFixture[str]) -> None:
    path = tmp_path / "image"
    size = 8192
    path.write_bytes(bytes(size))
    with (
        patch.object(core, "disk_info") as disk_info,
        patch.object(core, "revalidate_unmounted"),
        patch.object(core.backend, "partition_ranges", return_value=[]),
        patch.object(core.backend, "flush_device_cache") as flush,
        patch.object(os, "urandom", return_value=b"r" * size) as random_bytes,
    ):
        info = disk_info.return_value
        info.raw_node, info.total_size, info.block_size = str(path), size, 512
        if flush_error:
            flush.side_effect = core.DiskError("flush failed")
        status = shred_worker.run("sdg", "42", str(path), str(size), "512", "naive")
    random_bytes.assert_called_once_with(size)
    assert path.read_bytes() == b"r" * size
    flush.assert_called_once_with(str(path))
    assert status == (2 if flush_error else 0)
    output = capsys.readouterr()
    assert ("NAIVE SHRED COMPLETE" in output.out) != flush_error
    if flush_error:
        assert "All planned writes were submitted (8,192 bytes)" in output.err
        assert "Warning: device cache flush failed" in output.err
        assert "couldn't confirm the changes were saved" in output.err


@pytest.mark.parametrize(("operation", "detail", "submitted"), [
    ("pwrite", "write starting at byte 0", False),
    ("fsync", "Warning: fsync failed", True),
])
def test_naive_remote_io_error_identifies_stage(
    tmp_path: Path, operation: str, detail: str, submitted: bool, capsys: pytest.CaptureFixture[str],
) -> None:
    path = tmp_path / "image"
    path.write_bytes(bytes(8192))
    with (
        patch.object(core, "disk_info") as disk_info,
        patch.object(core, "revalidate_unmounted"),
        patch.object(core.backend, "partition_ranges", return_value=[]),
        patch.object(core.backend, "flush_device_cache") as flush,
        patch.object(os, operation, side_effect=OSError(121, "Remote I/O error")),
    ):
        info = disk_info.return_value
        info.raw_node, info.total_size, info.block_size = str(path), 8192, 512
        assert shred_worker.run("sdg", "42", str(path), "8192", "512", "naive") == 2
    flush.assert_not_called()
    output = capsys.readouterr()
    assert detail in output.err
    assert ("All planned writes were submitted" in output.err) == submitted
    assert "Remote I/O error" in output.err
    assert "NAIVE SHRED COMPLETE" not in output.out
