# Movie encoding and remux

Local movie commands use `ffmpeg` and `ffprobe`. Apple-native output requires macOS, Apple's Swift compiler, FFmpeg with `hevc_videotoolbox` and `aac_at`, and a working hardware HEVC decoder. Homebrew FFmpeg includes those encoders and the libvmaf filter.

## Apple-native output

| Command | Result |
|---|---|
| `tool movies optimize PATH...` | Write `<stem>-optimized.mp4` only if it meets the measured fidelity and savings policy. |
| `tool movies optimize --in-place PATH...` | Apply that same policy without changing the original MP4 path. Non-MP4 inputs and symlinks are left alone; omit the flag to optimize them to a sibling. |
| `tool movies convert PATH...` | Write `<stem>-converted.mp4` at the highest VideoToolbox quality. Enforce the delivery format and structure, but do not require a VMAF result or minimum savings. |
| `tool movies inspect PATH` | Report streams, chapters, and delivery format eligibility. For eligible MP4s run the required hardware decode check. |
| `tool movies compare ORIGINAL CANDIDATE` | Report model, sample count, mean and fifth-percentile VMAF, and the size difference between the two main files. |

`optimize` and `convert` accept directories recursively. They do not prompt, overwrite sibling files, or scan private staging directories. A marked optimized output that still meets the delivery format and passes hardware decode is skipped on a rerun. An unrelated HEVC source is not marked optimized; VP9 and AV1 are not Apple delivery formats.

The video is 4:2:0 HEVC Main 10 with the `hvc1` tag in MP4. Resolution and presentation cadence stay unchanged; flagged interlaced frames get single-rate deinterlacing. No crop or scale is applied. SDR/HDR color tags stay intact, and tagged HDR sources are checked for preservation of mastering-display and content-light metadata. Dolby Vision, detected dynamic HDR metadata, unsupported chroma or depth, and tracks that cannot be preserved are refused rather than silently discarded.

MP4-compatible audio is copied; other audio is encoded with AudioToolbox AAC without dropping channels. MP4 `mov_text` subtitles stay embedded. Other subtitles and their attachments are stream-copied to a same-stem Matroska `.mks` sidecar; use that sidecar with the MP4 in a player that supports it. The delivery MP4 and sidecar are validated before publication. The MP4 also must decode frames in a VideoToolbox session created with `RequireHardwareAcceleratedVideoDecoder`, in addition to an FFmpeg integrity pass.

## Optimization policy

For a typical movie, the optimizer draws eight evenly distributed short windows for search and another eight interleaved, disjoint windows for holdout. Short clips get fewer or shorter windows to keep them separate. The decoded search reel is reused across six VideoToolbox quality settings. Qualifying settings are ordered by measured video bytes on the search reel, not by the encoder's quality number. The smallest qualifying sample is tried on the full movie; at most one other setting is tried if the actual output misses a gate.

Search and final holdout each require mean VMAF ≥95 and fifth-percentile VMAF ≥90. The full MP4 **plus sidecars** must be at least 10% smaller than the source. These are initial calibration thresholds, not a claim about every scene. `optimize` leaves the source unchanged if no setting qualifies; a failed validation never publishes output.

SDR scoring prefers installed VMAF v1 models, selecting the 1080p or 4K model and the high-frame-rate variant when appropriate. If unavailable, it uses the built-in SDR v0 model for that resolution. Samples are scored at their native resolution, at 10-bit precision. HDR scoring requires a corresponding installed HDR v1 model and an HDR-capable `vmaf` executable built with zimg; it does not fall back to an SDR model. Models are discovered under `share/libvmaf/model` relative to the resolved `vmaf` executable prefix and the system prefixes.

Artifacts are staged on the destination filesystem and only complete files get final names. In-place replacement rechecks source identity immediately before atomic replacement; it does not rename the source away first. Multiple output files cannot be installed in one filesystem operation: an abrupt termination during publication can leave a complete sidecar without its MP4, but no incomplete file has a final name.

## Legacy presets

`tool movies encode --help` still lists the manual presets for one-off work. They can crop, scale, or use explicit HDR-to-SDR conversion. All legacy outputs get structural validation. Legacy `--delete` and `--in-place` now also require 10% total savings and measured fidelity, not an improved metadata score; transformations that prevent a like-for-like comparison are refused. Prefer `optimize` for unattended work and `convert` to enforce Apple playback even when the file grows.

## Initial Mac benchmark

Three alternating pairs on macOS 26.6.2, Apple M4 Pro (virtual, arm64, 12 logical CPUs), with Homebrew FFmpeg 9.0.2. The initial host snapshot showed 65% CPU idle and a 1-minute load average of 5.51; this was not a dedicated benchmark host. FFmpeg used automatic threading and the optimizer capped VMAF at eight threads. Each command read its own copy of a 60-second synthetic SDR clip and wrote a fresh output. Timings are end-to-end wall time from `/usr/bin/time -p` (including the hardware checker build for each optimizer invocation).

```sh
ffmpeg -f lavfi -i 'testsrc2=size=1280x720:rate=30' \
  -f lavfi -i 'sine=frequency=440:sample_rate=48000' -t 60 \
  -c:v libx264 -preset ultrafast -crf 12 -pix_fmt yuv420p -c:a aac source.mp4
```

| Command | Wall time (s) | Output bytes | Compare mean / p5 |
|---|---:|---:|---:|
| Base `64024af`: `tool movies encode --no-crop --progress plain hq INPUT.mp4` | 4.62, 4.46, 4.48 | 10,959,480 | 92.35 / 90.50 |
| `tool movies optimize INPUT.mp4` | 20.17, 19.70, 21.05 | 23,746,574 | 97.30 / 96.29 |

The optimizer selected quality 48 on the first full encode each time, saved 75.2% relative to the 95,770,187-byte source, and scored 97.28 mean / 96.50 p5 on the independent holdout. Both rows were also measured with `movies compare` on the same 240 sampled frames using `vmaf_v1.0.16_3d0h`; the smaller legacy result missed the mean threshold. **The optimizer took 4.50× the median legacy wall time, missing the initial ≤2× goal on this clip.** The result does not establish performance on feature-length media. Hardware-assisted source decoding and candidate scoring throughput remain work to measure on the target library.

The Mac checks also exercised in-place optimization and its idempotent rerun, multitrack conversion with a lossless subtitle sidecar, single-rate deinterlacing, and PQ/BT.2020 conversion with a required hardware decode. HDR optimization was not benchmarked: this Homebrew installation did not include HDR v1 models or a `vmaf` executable with the HDR color options.

## Other conversions

- `movies mkvtomp4` defaults to dry-run. With `--apply`, it copies MP4-compatible streams, converts compatible text subtitles, and extracts unsupported audio/subtitles into sidecars. All outputs are staged before publication; existing paths are preserved. Unsupported or missing video is refused.
- `movies loudnorm` requests −16 LUFS and −1.5 dBTP. It measures integrated loudness and true peak with FFmpeg's null muxer, then applies a linear gain that lands integrated loudness on target without breaching −1.5 dBTP, bounded by the applicable peak limit. An input near target (|gain| < 0.1 dB) is left alone. Invalid measurements fail, and an existing output is skipped.
- `movies merge-srt DIR` replaces matched MP4/MKV containers with subtitle-bearing versions, then attempts to trash the merged SRT.
