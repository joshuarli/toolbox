# Movie media fixtures

The committed files in the generated fixture directory are small real MP4/MKV samples used by encoder and remux tests to exercise stream properties that ffprobe must inspect.

The fixture files are checked in directly. There is no in-repository regeneration script.

- `french-sub-two-audio.mkv`: 2-second 640x360 HEVC/AAC source remuxed from `bloated-mpeg2.mkv` (deliberately low-quality encode, quality score below the re-encode skip threshold) with two AAC audio tracks (eng, jpn) and one French SubRip track. Used by destructive-encode preservation regressions.
