# `tool movies`

The `movies` commands encode, inspect, audit, remux, and normalize local video files, and build a static library page. Local video operations use `ffmpeg` and `ffprobe`.

Run `uv run tool movies --help` or `uv run tool movies <command> --help` for current options.

## Local files

| Command | Use |
|---|---|
| `prepare` | Start here. Point it at a directory: matching `.srt` files are merged in and each movie becomes an Apple-ready MP4, smaller where measured quality allows. Sources are kept. |
| `optimize` | Keep smaller output only if measured fidelity qualifies. Use `--in-place` to replace qualifying MP4s at their existing paths. |
| `convert` | Write an Apple-native MP4 with measured fidelity, growing at most 3× the source. |
| `inspect` | Report streams, color, chapters, and Apple delivery compatibility. |
| `compare` | Measure sampled VMAF and compare container sizes. |
| `encode` | Legacy manual presets. Use `optimize` or `convert` for normal work; see [movies-encoding.md](movies-encoding.md). |
| `scan` | Audit video files for encode quality issues. Defaults to the current directory. |
| `mkvtomp4` | Plan a remux of MKV files to MP4, refusing video AVFoundation cannot decode. Dry-run by default; `--apply` writes outputs. |
| `loudnorm` | Normalize the first audio stream and write a sibling output when normalization is needed. |
| `merge-srt` | Merge matching sidecar SRT files into MP4/MKV files in a directory, refusing video AVFoundation cannot decode. |
| `generate-library` | Generate a static movie-library page or fetch metadata for one title. |

`generate-library` needs a TMDb API key in `TMDB_API_KEY`; when unset, the key is read with `vault get TMDB_API_KEY`. Cached metadata is used without a key.

Examples:

```sh
uv run tool movies prepare ~/Downloads/movies
uv run tool movies optimize ~/Movies
uv run tool movies convert ~/Movies/source.mkv
uv run tool movies inspect ~/Movies/source-converted.mp4
uv run tool movies compare ~/Movies/source.mkv ~/Movies/source-converted.mp4
uv run tool movies scan ~/Movies
uv run tool movies mkvtomp4 ~/Movies/source.mkv
```
