# tool

Personal command-line tools for disks and movie files.

## Install and run

No Python is involved at runtime: `tool` is a shell launcher that downloads the pinned XSH runtime on first use. Building the wheel needs `uv`.

```sh
git clone https://github.com/joshuarli/toolbox.git ~/repos/toolbox
cd ~/repos/toolbox
./tool --help
```

To install the launcher and XSH modules into an environment instead, build and install the wheel (`uv build`, then install `dist/*.whl`); the installed `tool` command works from any directory.


Run `tool --help` for the complete command reference and examples, or `tool <name> --help` for a command page. Start with the [movie guide](docs/movies.md) or [disk guide](docs/disk.md).

`tool disk` lists disks; its `info`, `scan` and `bench` commands only read, while `tool disk qualify` and `tool disk shred` destroy data on the selected whole disk. By default `shred` scrambles disk and partition edges and scattered regions with random bytes. Files may remain recoverable. `shred --ata` uses the drive's ATA Enhanced Security Erase when supported; `shred --overwrite` selects a slower zero pass with full read-back verification. `tool movies prepare DIR` turns a directory of movies and matching `.srt` files into Apple-ready MP4s. `tool movies optimize ~/Movies` writes smaller, fidelity-checked siblings; add `--in-place` to replace qualifying MP4s. Use `movies convert` to make an AV1, VP9 or other source Apple players cannot decode playable; it permits growth up to 3× the source.

## Configuration and data

- `movies generate-library` needs a TMDb API key in `TMDB_API_KEY`; when unset, the key is read from `vault`.
- Movie data defaults to `~/.local/share/tool/movies` (`XDG_DATA_HOME` respected); `MOVIES_DATA_DIR` overrides it.
- Movie optimization requires macOS, a Swift compiler and FFmpeg with VideoToolbox, AudioToolbox, and libvmaf (for example, Homebrew FFmpeg); `movies prepare --ffmpeg-only` also needs libx265. See the [encoding guide](docs/movies-encoding.md).

This repository does not declare a license.
