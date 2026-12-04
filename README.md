# tool

Personal command-line tools for removable disks and movie files.

## Install and run

Requires `uv` and Python 3.15 or newer.

```sh
git clone https://github.com/joshuarli/toolbox.git ~/repos/toolbox
cd ~/repos/toolbox
uv sync
uv run tool --help
```

Letterboxd browser commands (`scrape`, `seed-year`, `login`, and others) need shadowdriver, a private local package that is not installed by `uv sync`. If you have a shadowdriver checkout, install it into this environment:

```sh
uv pip install -e ~/d/shadowdriver/py
```

Browser commands report how to do this if shadowdriver is missing. The rest of the toolbox, including local movie encoding, needs no extra setup.

Run `uv run tool --help` for the complete command reference and examples, or `uv run tool <name> --help` for a command page. Start with the [movie guide](docs/movies.md) or [disk guide](docs/sd.md).

A normal `tool sd` run erases the selected whole disk. Movie encodes normally write beside their sources; destructive flags change that behavior.

## Configuration and data

- `movies generate-library` needs a TMDb API key in `TMDB_API_KEY`; when unset, the key is read from `vault`.
- Movie data defaults to `var/letterboxd` under the package's project root; `MOVIES_DATA_DIR` overrides it.
- Movie encoding requires the FFmpeg encoders described in the [encoding guide](docs/movies-encoding.md), including AudioToolbox for selected audio tracks.

This repository does not declare a license.
