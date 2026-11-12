import os
import shutil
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
    fd = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o666)
    created = os.fstat(fd)
    identity = (created.st_dev, created.st_ino)
    try:
        with staged.open("rb") as source, os.fdopen(fd, "wb", closefd=False) as target:
            shutil.copyfileobj(source, target)
            target.flush()
            os.fsync(fd)
    except BaseException:
        try:
            remove_if_same_identity(output, identity)
        finally:
            os.close(fd)
        raise
    else:
        try:
            os.close(fd)
        except OSError:
            remove_if_same_identity(output, identity)
            raise
        return identity


def publish_one(staged: Path, output: Path) -> tuple[int, int]:
    staged_stat = staged.stat()
    identity = (staged_stat.st_dev, staged_stat.st_ino)
    try:
        os.link(staged, output)
    except FileExistsError as e:
        raise FileExistsError(f"output already exists: {output}") from e
    except OSError:
        try:
            return copy_exclusive(staged, output)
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


def atomic_replace(staged: Path, output: Path) -> None:
    fsync_file(staged)
    os.replace(staged, output)
    fsync_directory(output.parent)
