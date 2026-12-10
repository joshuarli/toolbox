import errno
import os
import signal
import stat
import subprocess
import sys

import pytest

from tool.movies import publish


def test_copy_exclusive_preserves_existing_and_returns_created_identity(tmp_path):
    staged = tmp_path / "stage"
    output = tmp_path / "output"
    staged.write_bytes(b"payload")
    identity = publish.copy_exclusive(staged, output)
    stat = output.stat()
    assert identity == (stat.st_dev, stat.st_ino)
    assert output.read_bytes() == b"payload"
    staged.write_bytes(b"replacement")
    with pytest.raises(FileExistsError):
        publish.copy_exclusive(staged, output)
    assert output.read_bytes() == b"payload"


def test_copy_failure_removes_only_created_output(monkeypatch, tmp_path):
    staged = tmp_path / "missing"
    output = tmp_path / "output"
    with pytest.raises(FileNotFoundError):
        publish.copy_exclusive(staged, output)
    assert not output.exists()

    staged.write_bytes(b"payload")
    def fail_copy(_source, target):
        target.write(b"partial")
        raise OSError("copy failed")

    monkeypatch.setattr(publish.shutil, "copyfileobj", fail_copy)
    with pytest.raises(OSError, match="copy failed"):
        publish.copy_exclusive(staged, output)
    assert not output.exists()


def test_killed_cross_device_copy_does_not_leave_final_path(tmp_path):
    staged = tmp_path / "staged"
    output = tmp_path / "output"
    staged.write_bytes(b"original")
    run = subprocess.run(
        [sys.executable, "-c", """
import errno
import os
import signal
import sys
from pathlib import Path
from tool.movies import publish

def cross_device(*args):
    raise OSError(errno.EXDEV, "cross-device link")

def killed_during_copy(source, target):
    target.write(b"partial")
    target.flush()
    os.kill(os.getpid(), signal.SIGKILL)

publish.os.link = cross_device
publish.shutil.copyfileobj = killed_during_copy
publish.publish_one(Path(sys.argv[1]), Path(sys.argv[2]))
""", str(staged), str(output)],
        check=False,
    )
    assert run.returncode == -signal.SIGKILL
    assert not output.exists()
    assert staged.read_bytes() == b"original"


def test_remove_only_matching_identity(tmp_path):
    output = tmp_path / "output"
    output.write_bytes(b"first")
    original = output.stat()
    identity = (original.st_dev, original.st_ino)
    replacement = tmp_path / "replacement"
    replacement.write_bytes(b"replacement")
    replacement.replace(output)
    publish.remove_if_same_identity(output, identity)
    assert output.read_bytes() == b"replacement"
    current = output.stat()
    publish.remove_if_same_identity(output, (current.st_dev, current.st_ino))
    assert not output.exists()
    publish.remove_if_same_identity(output, identity)


def test_publish_returns_identities_and_rolls_back_on_collision(tmp_path):
    first = tmp_path / "stage1"
    second = tmp_path / "stage2"
    first.write_bytes(b"one")
    second.write_bytes(b"two")
    out1 = tmp_path / "out1"
    out2 = tmp_path / "out2"
    result = publish.publish_outputs([(first, out1), (second, out2)])
    assert [path for path, _ in result] == [out1, out2]
    assert [identity for _, identity in result] == [(p.stat().st_dev, p.stat().st_ino) for p in (out1, out2)]
    assert [out1.read_bytes(), out2.read_bytes()] == [b"one", b"two"]
    out1.unlink()
    with pytest.raises(FileExistsError, match="output already exists"):
        publish.publish_outputs([(first, out1), (second, out2)])
    assert not out1.exists()
    assert out2.read_bytes() == b"two"


def test_publish_fallback_collision_preserves_existing(monkeypatch, tmp_path):
    staged = tmp_path / "stage"
    output = tmp_path / "output"
    staged.write_bytes(b"new")
    output.write_bytes(b"old")
    def unsupported(*_args):
        raise OSError(errno.EOPNOTSUPP, "unsupported")

    monkeypatch.setattr(publish.os, "link", unsupported)
    with pytest.raises(FileExistsError, match="output already exists"):
        publish.publish_one(staged, output)
    assert output.read_bytes() == b"old"


def test_symlink_replacement_is_not_removed(tmp_path):
    target = tmp_path / "target"
    output = tmp_path / "output"
    target.write_bytes(b"target")
    stat = target.stat()
    output.symlink_to(target)
    publish.remove_if_same_identity(output, (stat.st_dev, stat.st_ino))
    assert output.is_symlink()
    assert target.read_bytes() == b"target"


def test_close_failure_removes_copied_output(monkeypatch, tmp_path):
    staged = tmp_path / "stage"
    output = tmp_path / "output"
    staged.write_bytes(b"payload")
    close = publish.os.close

    def fail_close(fd):
        close(fd)
        raise OSError("close failed")

    monkeypatch.setattr(publish.os, "close", fail_close)
    with pytest.raises(OSError, match="close failed"):
        publish.copy_exclusive(staged, output)
    assert not output.exists()


def test_publication_reports_all_cleanup_failures(monkeypatch, tmp_path):
    staged = [tmp_path / f"stage{i}" for i in range(3)]
    outputs = [tmp_path / f"out{i}" for i in range(3)]
    for path in staged:
        path.write_bytes(b"payload")
    outputs[2].write_bytes(b"existing")
    remove = publish.remove_if_same_identity

    def fail_cleanup(output, identity):
        remove(output, identity)
        raise OSError(f"cannot clean {output.name}")

    monkeypatch.setattr(publish, "remove_if_same_identity", fail_cleanup)
    with pytest.raises(RuntimeError) as exc:
        publish.publish_outputs(list(zip(staged, outputs, strict=True)))
    assert str(exc.value) == (
        f"output publication failed: output already exists: {outputs[2]}; "
        "cleanup failed: cannot clean out1; cannot clean out0"
    )
    assert isinstance(exc.value.__cause__, FileExistsError)
    assert not outputs[0].exists()
    assert not outputs[1].exists()
    assert outputs[2].read_bytes() == b"existing"


def test_copy_creates_non_executable_file_with_clear_umask(tmp_path):
    staged = tmp_path / "stage"
    output = tmp_path / "output"
    staged.write_bytes(b"payload")
    previous = os.umask(0)
    try:
        publish.copy_exclusive(staged, output)
    finally:
        os.umask(previous)
    assert stat.S_IMODE(output.stat().st_mode) == 0o666
