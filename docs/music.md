# `tool music`

Run `uv run tool music --help` or command help for flags.

| Command | Behavior |
|---|---|
| `art` | Fetches covers by stored MusicBrainz release identity and embeds them or saves a sidecar. See [artwork](music-art.md). |
| `audit` | Reports complete, missing-identity, missing-album, untagged, and partial files through the shared tag adapter. Read-only and offline; `--json` supports scripting. |
| `scan` | Reports codecs, bitrate, artwork, tags, spectral heuristics, and mastering flags without writing. See [scan verdicts](music-scan.md). |
| `tag` | Selects and writes metadata for one file, then renames it to the selected title when the destination is free. `--read` is offline; `--force` refreshes identity; `-y` skips write confirmation. |
| `autotag` | Skips complete files, remuxes supported containers, and writes unambiguous matches. `--dry-run` lists the queue. An existing same-stem conversion is reused. `--delete-source` removes the original only after the target's duration is within the larger of 0.5 s or 1% and its decoded audio matches over the span both files share; otherwise the source is kept and the failure reported. |
| `resolve` | Chooses a release edition for an identified recording. Ambiguous cases remain for `tag`; `--dry-run` lists the queue. |
| `match-album` | Matches pending files in a folder to a release, then enriches and writes them individually. Later failure can leave earlier files updated. `--dry-run` prints the mapping. |
| `suggest` | Ranks artists using MusicBrainz and ListenBrainz. It may tag playlist files; `--no-tag` prevents writes. |
| `transcode` | Remuxes to a taggable native container when possible, otherwise encodes to 320 kbps AAC/M4A. Without `-o` or `--encode`, already-taggable inputs are left alone. |

See [tagging and identity](music-tagging.md) for completeness, matching, fallback, and release rules. `autotag` reports ambiguous matches as `needs-manual` and unsupported lossless conversions as `needs-conversion`. AcoustID service rejection stops the run.

Transcode defaults to a same-stem sibling with the codec's native extension (`.opus`, `.ogg`, `.flac`, or `.m4a`), or `.m4a` for encoding. `-o` selects one input's output; existing outputs require `--overwrite`. `scan` and `transcode` need `ffprobe`/`ffmpeg`. Fingerprinting needs `fpcalc` and `ACOUSTID_API_KEY`, read from `vault` when unset.

Suggestions seed from playlist artist credits, resolve missing MBIDs by name, query ListenBrainz, and exclude artists already in the library. Auto-tagging uses the shared guarded matching rules above. The default exclusion library is `~/Sync/M`; `--library` overrides it.
