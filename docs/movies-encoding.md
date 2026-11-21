# Movie encoding and remux

Local conversion commands use `ffmpeg` and `ffprobe`. See [encode.py](../src/tool/movies/encode.py), [mkvtomp4.py](../src/tool/movies/mkvtomp4.py), and [loudnorm.py](../src/tool/movies/loudnorm.py).

## Encode

Run `tool movies encode --help` for presets and flags. Outputs use MP4, HEVC video, and AAC audio. Hardware presets require `hevc_videotoolbox`; `x265-hq` uses `libx265`. Every selected audio track uses Apple's `aac_at`, including with software video encoding.

The default output is a sibling named `<stem>-encoded-<preset>.mp4`; an output present during task preparation is skipped, and publication refuses to replace one that appears later. Black-border detection is enabled by default; it is vetoed when credible samples show active picture beyond a modal crop, and it widens to cover those samples instead. Use `--no-crop` for films with changing aspect ratios.

The source quality check skips scores of 72 or higher, except sources flagged `not_h265` (currently H.264 and VP8). `--yes` forces an otherwise skipped re-encode. This score measures codec, bitrate, bit depth, and related metadata, not perceptual fidelity.

| Mode | Current behavior |
|---|---|
| Default | Keeps the source and writes a sibling output. |
| `--delete` | Stages in the destination filesystem, validates structure and the metadata/size/BPP gate, publishes the output and sidecars with no-clobber semantics, and only then removes the source. |
| `--in-place` | Accepts MP4 inputs, stages in the destination filesystem, validates structure, renames the source aside, rechecks its identity, then atomically renames the encoded output onto the original path, and intentionally omits the score gate. The original path is briefly empty between the two renames. |

`--delete` and `--in-place` are mutually exclusive and reject `--yes`. `--tmp-dir` selects scratch space for either destructive mode and must be on the same filesystem as each destination; otherwise staging is destination-local. Every final path in a batch — outputs and sidecars — is validated for collisions before any work starts. Publication publishes with `O_EXCL` semantics and rolls back only artifacts created by the operation; an existing destination is never overwritten. A replace happens only while the source still matches the file that was probed (device, inode, mtime, size); otherwise the operation refuses and keeps the staged output.

Destructive modes validate structure before any publication: selected stream counts and identities (video `hevc`, audio `aac` with matching track languages), timeline coverage within a codec-appropriate tolerance, geometry and cadence after declared transforms, expected MP4 subtitle codecs, and a decode-integrity pass when the ffmpeg build has a null muxer. A higher codec/bitrate score does not establish fidelity or completeness; the in-place mode keeps this structural gate even though it intentionally skips the score/size comparison.

## Tracks and color

Without terminal input, destructive modes keep every supported track: all audio tracks and all subtitle tracks that MP4 or supported sidecars can carry. Losing a track automatically is never implicit — a source whose subtitles include codecs with no supported representation (for example ASS/SSA or image-based formats) is refused for `--delete`/`--in-place` until it is run interactively, where track choice is explicit. In a terminal, selection prompts as before.

Compatible text subtitles become MP4 `mov_text`. Selected VobSub/DVD subtitles become `.mks` sidecars whose contents are probed before publication. Output omits other image subtitles, ASS/SSA subtitles, and font attachments.

HDR-tagged sources stop by default. `--hdr-policy retag` changes tags without changing pixel values and is suitable only for pixels that are already SDR. `tonemap` applies an HDR-to-SDR filter; both policies emit BT.709 tags. VideoToolbox inspects source chroma/depth and refuses unsupported formats. Destructive `x265-hq` preserves the source chroma layout (4:2:0, 4:2:2, or 4:4:4, 10-bit); other layouts, or depths beyond 10 bits, refuse instead of reducing. Non-destructive `x265-hq` keeps its historical 10-bit 4:2:0 output.

## Other conversions

- `movies mkvtomp4` defaults to dry-run. With `--apply`, it copies MP4-compatible streams, converts compatible text subtitles, and extracts unsupported audio/subtitles into sidecars. All outputs are staged before publication; existing paths are preserved. Unsupported or missing video is refused.
- `movies loudnorm` requests −16 LUFS and −1.5 dBTP. It measures integrated loudness and true peak with FFmpeg's null muxer, then applies a linear gain that lands integrated loudness on target without breaching −1.5 dBTP, bounded by the applicable peak limit. An input near target (|gain| < 0.1 dB) is left alone. Invalid measurements fail, and an existing output is skipped.
- `movies merge-srt DIR` replaces matched MP4/MKV containers with subtitle-bearing versions, then attempts to trash the merged SRT.
