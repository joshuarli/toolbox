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

Letterboxd browser commands (`scrape`, `seed-year`, `login`, and others) need shadowdriver, which the `browser` extra installs at the locked version:

```sh
uv sync --extra browser
```

Browser commands report how to do this if shadowdriver is missing. Local movie commands do not need the browser extra.

Run `uv run tool --help` for the complete command reference and examples, or `uv run tool <name> --help` for a command page. Start with the [movie guide](docs/movies.md) or [disk guide](docs/sd.md).

A normal `tool sd` run erases the selected whole disk. `uv run tool movies optimize ~/Movies` writes smaller, fidelity-checked siblings; add `--in-place` to replace qualifying MP4s. Use `movies convert` if Apple-native playback matters more than size.

## Configuration and data

- `movies generate-library` needs a TMDb API key in `TMDB_API_KEY`; when unset, the key is read from `vault`.
- Movie data defaults to `var/letterboxd` under the package's project root; `MOVIES_DATA_DIR` overrides it.
- Movie optimization requires macOS, a Swift compiler and FFmpeg with VideoToolbox, AudioToolbox, and libvmaf (for example, Homebrew FFmpeg). See the [encoding guide](docs/movies-encoding.md).

This repository does not declare a license.
