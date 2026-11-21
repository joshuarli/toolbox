# tool

Personal command-line tools for removable disks, movie files, and music libraries.

## Install and run

Requires `uv` and Python 3.15 or newer. The lockfile expects this checkout at `~/repos/toolbox` and shadowdriver at `~/d/shadowdriver`, because the path source `../../d/shadowdriver/py` is relative and uv does not expand `~`:

```sh
git clone https://github.com/joshuarli/toolbox.git ~/repos/toolbox
git clone https://github.com/joshuarli/shadowdriver.git ~/d/shadowdriver
cd ~/repos/toolbox
uv sync
uv run tool --help
```

Letterboxd browser commands also need `uv sync --extra browser`. The optional dependency resolves to the shadowdriver Python package in `~/d/shadowdriver/py`.

Run `uv run tool <name> --help` for options. Start with the [movie guide](docs/movies.md), [music guide](docs/music.md), or [disk guide](docs/sd.md).

A normal `tool sd` run erases the selected whole disk. Movie encodes and music transcodes normally write beside their sources; destructive flags change that behavior.

## Configuration and data

- `music tag` needs `fpcalc` and `ACOUSTID_API_KEY`; when unset, the key is read from `vault`.
- Movie data defaults to `var/letterboxd` under the package's project root; `MOVIES_DATA_DIR` overrides it.
- Movie encoding requires the FFmpeg encoders described in the [encoding guide](docs/movies-encoding.md), including AudioToolbox for selected audio tracks.

This repository does not declare a license.
