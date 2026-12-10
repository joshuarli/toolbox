import ctypes
import errno
import os
import shutil
import sys
import tempfile
from pathlib import Path


def remove_if_same_identity(output: Path, identity: tuple[int, int]) -> None:
    try:
        current = os.stat(output, follow_symlinks=False)
    except FileNotFoundError:
        return
    if (current.st_dev, current.st_ino) == identity:
        try:
            os.unlink(output)
        except FileNotFoundError:
            pass


def copy_exclusive(staged: Path, output: Path) -> tuple[int, int]:
    directory = Path(tempfile.mkdtemp(prefix=".publishing-", dir=output.parent))
    local = directory / "payload"
    try:
        fd = os.open(local, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o666)
        try:
            created = os.fstat(fd)
            with staged.open("rb") as source, os.fdopen(fd, "wb", closefd=False) as target:
                shutil.copyfileobj(source, target)
                target.flush()
                os.fsync(fd)
        finally:
            os.close(fd)
        rename_exclusive(local, output)
        return created.st_dev, created.st_ino
    finally:
        local.unlink(missing_ok=True)
        directory.rmdir()


def rename_exclusive(staged: Path, output: Path) -> None:
    libc = ctypes.CDLL(None, use_errno=True)
    source, destination = os.fsencode(staged), os.fsencode(output)
    if sys.platform == "darwin":
        status = libc.renamex_np(source, destination, ctypes.c_uint(0x4))
    elif sys.platform == "linux" and hasattr(libc, "renameat2"):
        status = libc.renameat2(-100, source, -100, destination, ctypes.c_uint(1))
    else:
        raise OSError(errno.ENOTSUP, "atomic no-clobber rename unavailable")
    if status:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), output)


def publish_one(staged: Path, output: Path) -> tuple[int, int]:
    staged_stat = staged.stat()
    identity = (staged_stat.st_dev, staged_stat.st_ino)
    try:
        try:
            os.link(staged, output)
        except OSError as error:
            if error.errno == errno.EXDEV:
                return copy_exclusive(staged, output)
            if error.errno not in {errno.EOPNOTSUPP, errno.ENOSYS, errno.EPERM}:
                raise
            fsync_file(staged)
            rename_exclusive(staged, output)
    except FileExistsError as e:
        raise FileExistsError(f"output already exists: {output}") from e
    return identity


def publish_outputs(staged_outputs: list[tuple[Path, Path]]) -> list[tuple[Path, tuple[int, int]]]:
    published: list[tuple[Path, tuple[int, int]]] = []
    try:
        for staged, output in staged_outputs:
            identity = publish_one(staged, output)
            published.append((output, identity))
    except OSError as publish_error:
        cleanup_errors: list[OSError] = []
        for output, identity in reversed(published):
            try:
                remove_if_same_identity(output, identity)
            except OSError as e:
                cleanup_errors.append(e)
        if cleanup_errors:
            details = "; ".join(str(e) for e in cleanup_errors)
            raise RuntimeError(f"output publication failed: {publish_error}; cleanup failed: {details}") from publish_error
        raise
    return published


def fsync_file(path: Path) -> None:
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def fsync_directory(path: Path) -> None:
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


type SourceIdentity = tuple[int, int, int, int]


def source_identity(path: Path) -> SourceIdentity:
    current = path.stat(follow_symlinks=False)
    return current.st_dev, current.st_ino, current.st_mtime_ns, current.st_size


def atomic_replace(staged: Path, output: Path, expected: SourceIdentity | None) -> None:
    fsync_file(staged)
    if expected is None or source_identity(output) != expected:
        raise OSError(f"source identity changed or was not captured: {output}")
    os.replace(staged, output)
