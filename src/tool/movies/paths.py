import os
from pathlib import Path


def data_dir() -> Path:
    default = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local" / "share")) / "tool" / "movies"
    return Path(os.environ.get("MOVIES_DATA_DIR", default)).expanduser()
