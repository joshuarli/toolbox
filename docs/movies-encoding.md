# Movie encoding and remux

Local conversion commands use `ffmpeg` and `ffprobe`. See [encode.py](../src/tool/movies/encode.py), [mkvtomp4.py](../src/tool/movies/mkvtomp4.py), and [loudnorm.py](../src/tool/movies/loudnorm.py).

## Encode

Run `tool movies encode --help` for presets and flags. Outputs use MP4, HEVC video, and AAC audio. Hardware presets require `hevc_videotoolbox`; `x265-hq` uses `libx265`. Every selected audio track uses Apple's `aac_at`, including with software video encoding.

The default output is a sibling named `<stem>-encoded-<preset>.mp4`; an output present during task preparation is skipped. Black-border detection is enabled by default. Use `--no-crop` for films with changing aspect ratios: the current majority-vote detector can cut active picture in expanded scenes.

The source quality check skips scores of 72 or higher, except sources flagged `not_h265` (currently H.264 and VP8). `--yes` forces an otherwise skipped re-encode. This score measures codec, bitrate, bit depth, and related metadata, not perceptual fidelity.

| Mode | Current behavior |
|---|---|
| Default | Keeps the source and writes a sibling output. |
| `--delete` | Encodes in scratch, applies the metadata/size/BPP gate, extracts selected sidecars, removes the source, then moves the output to its final name. |
| `--in-place` | Accepts MP4 inputs, encodes in scratch, extracts selected sidecars, removes the original, then moves the output back to that path. It intentionally omits the score gate. |

`--delete` and `--in-place` are mutually exclusive and reject `--yes`. `--tmp-dir` selects scratch space for either destructive mode. Neither mode currently proves full media preservation, and a failed final publication can lose the original. Keep a separate source copy while the [preservation findings](../TODO.md) remain open.

## Tracks and color

Without terminal input, selection keeps the first audio stream and English text subtitles. In a terminal, multiple audio tracks prompt for selection; subtitle selection defaults to all supported tracks. Destructive modes currently treat these defaults as permission to omit other tracks.

Compatible text subtitles become MP4 `mov_text`. Selected VobSub/DVD subtitles become `.mks` sidecars. Normal output omits other image subtitles, ASS/SSA subtitles, and font attachments. Destructive preflight can reject unsupported selected subtitles, but it does not protect tracks absent from selection. The sidecar writer can overwrite an existing path.

HDR-tagged sources stop by default. `--hdr-policy retag` changes tags without changing pixel values and is suitable only for pixels that are already SDR. `tonemap` applies an HDR-to-SDR filter; both policies emit BT.709 tags. VideoToolbox inspects source chroma/depth and refuses unsupported formats. `x265-hq` always emits 10-bit 4:2:0.

## Other conversions

- `movies mkvtomp4` defaults to dry-run. With `--apply`, it copies MP4-compatible streams, converts compatible text subtitles, and extracts unsupported audio/subtitles into sidecars. All outputs are staged before publication; existing paths are preserved. Unsupported or missing video is refused.
- `movies loudnorm` requests −16 LUFS and −1.5 dBTP, then uses a measured offset to change the first audio stream while copying the others. Its current gain calculation can skip very quiet input incorrectly; see [the backlog](../TODO.md). Invalid measurements fail, and an existing output is skipped.
- `movies merge-srt DIR` replaces matched MP4/MKV containers with subtitle-bearing versions, then attempts to trash the merged SRT.
