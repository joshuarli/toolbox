# Movie encoding and remux

Local movie commands use `ffmpeg` and `ffprobe`. Apple-native output requires macOS, Apple's Swift compiler, FFmpeg with `hevc_videotoolbox` and `aac_at`, and a working hardware HEVC decoder. Homebrew FFmpeg includes those encoders and the libvmaf filter.

For loudness normalization, the first audio stream uses FFmpeg's AAC encoder on Linux and AudioToolbox on macOS. A missing encoder fails the conversion.

## Prepare

`tool movies prepare PATH...` writes `<stem>.mp4` beside each movie, searching directories recursively. An MP4 source that needs work gets `<stem>-prepared.mp4`. It never overwrites or deletes anything; prepared or already Apple-ready files are skipped on a rerun.

**Video.** H.264 is re-encoded to 10-bit HEVC with VideoToolbox when the result passes a VMAF gate (mean ≥90, fifth percentile ≥85) and is at least 10% smaller. Otherwise its video is copied unchanged, as is HEVC that Apple players can decode. Video they cannot decode is always re-encoded, up to 3× the source size. The smallest passing setting is chosen on eight sampled scenes. Sampled sizes run high (by up to 1.5× in practice), so they only rule out clear misses; the finished file's size decides. That file is then measured on eight other scenes, and the next passing setting is tried once if it misses.

`--ffmpeg-only` encodes on the CPU with FFmpeg's x265 (`medium`, CRF 26 to 18) and requires VMAF mean ≥95 and fifth percentile ≥90. It gives better quality for the size but is several times slower. The size rules are the same.

**Subtitles.** `movie.srt` and language-suffixed files such as `movie.en.srt` or `movie.pt-BR.forced.srt` become embedded tracks, the first one on by default. Without a suffix the language is recorded as undetermined. Embedded text subtitles are converted as well. Image subtitles, and the styled originals of ASS subtitles with their fonts, go to a same-stem `.mks`. Cover art and data tracks are left out, with a message.

**Checks.** Before publication the output passes the track, timing, chapter, color and hardware-decode checks used by `optimize`, and every SRT cue must appear at its original time.

`prepare` uses the `ffmpeg` on `PATH` if it has libvmaf, AudioToolbox AAC and the selected encoder, and otherwise an installed Homebrew one, linked or not.

The VideoToolbox gate is lower than the one `optimize` uses because VideoToolbox could not reach 95/90 and save space on typical web releases. Video bitrates on eight three-second scenes per movie (M5 Max, busy host, Homebrew FFmpeg, `vmaf_v1.0.16_3d0h`, mean / p5):

| H.264 source, bitrate with audio | VideoToolbox, smallest passing 90/85 | x265 `medium`, CRF 22 |
|---|---:|---:|
| 1080p, 5.39 Mb/s | 2.64 Mb/s (q=48), 90.73 / 85.69 | 3.86 Mb/s, 95.75 / 92.20 |
| 720p, 3.19 Mb/s | 1.48 Mb/s (q=52), 90.69 / 87.37 | 1.52 Mb/s, 95.34 / 93.67 |
| 1080p, 5.52 Mb/s | 4.53 Mb/s (q=48), 91.93 / 86.49 | not measured |
| 1080p, 4.88 Mb/s | 3.55 Mb/s (q=48), 91.45 / 85.73; full encodes missed the gate or size: copied | not measured |
| 1080p, 5.49 Mb/s | 4.94 Mb/s (q=52), 90.54 / 85.97; full encode saved under 10%: copied | not measured |
| Grainy 1080p, 4.64 Mb/s | none up to q=58: copied | 5.63 Mb/s, 94.15 / 91.01: copied |

VideoToolbox encoded 1080p at about 430–460 fps and x265 at about 45–75 fps.

## Apple-native output

| Command | Result |
|---|---|
| `tool movies optimize PATH...` | Write `<stem>-optimized.mp4` only if it meets the measured fidelity and savings policy. |
| `tool movies optimize --in-place PATH...` | Apply that same policy without changing the original MP4 path. Non-MP4 inputs and symlinks are left alone; omit the flag to optimize them to a sibling. |
| `tool movies convert PATH...` | Write `<stem>-converted.mp4` from the smallest VideoToolbox quality that meets the same holdout VMAF gates as optimization, refusing any result above 3× the source size. Delivery-grade HEVC is stream-copied instead. |
| `tool movies inspect PATH` | Report streams, chapters, and delivery format eligibility. For eligible MP4s run the required hardware decode check. |
| `tool movies compare ORIGINAL CANDIDATE` | Report model, sample count, mean and fifth-percentile VMAF, and the size difference between the two main files. |

`optimize` and `convert` accept directories recursively. They do not prompt, overwrite sibling files, or scan private staging directories. A marked optimized output that still meets the delivery format and passes hardware decode is skipped on a rerun. The marker records the policy version, VMAF model and digest, and quality setting; output marked under a prior policy is kept as-is, never re-encoded to chase a policy change. An unrelated HEVC source is not marked optimized. AV1 and VP9 sources are always re-encoded, because AVFoundation cannot decode them.

The video is 4:2:0 HEVC Main 10 with the `hvc1` tag in MP4. Resolution and presentation cadence stay unchanged; flagged interlaced frames get single-rate deinterlacing. No crop or scale is applied. SDR/HDR color tags stay intact, and tagged HDR sources are checked for preservation of mastering-display and content-light metadata. Dolby Vision, detected dynamic HDR metadata, unsupported chroma or depth, and tracks that cannot be preserved are refused rather than silently discarded.

MP4-compatible audio is copied; other audio is encoded with AudioToolbox AAC without dropping channels. MP4 `mov_text` subtitles stay embedded. Other subtitles and their attachments are stream-copied to a same-stem Matroska `.mks` sidecar; use that sidecar with the MP4 in a player that supports it. The delivery MP4 and sidecar are validated before publication: track disposition, duration, channel layout, relative audio/video offset, and HDR metadata sampled at the start, middle, and end of the file. The MP4 also must decode every frame in a VideoToolbox session created with `RequireHardwareAcceleratedVideoDecoder`, in addition to an FFmpeg integrity pass.

## Optimization policy

For a typical movie, the optimizer draws eight evenly distributed short windows for search and another eight interleaved, disjoint windows for holdout. Short clips get fewer or shorter windows to keep them separate. Eight VideoToolbox quality settings share one decoded search reel, with at most two candidates in progress; the ladder is finer above 62, where one step otherwise doubles the output. The optimizer asks VideoToolbox to prioritize speed for both sample and full encodes. It scores in order of measured video bytes, stopping when it has the two smallest qualifying settings; ties are scored before that decision. The smallest qualifying sample is tried on the full movie while the source holdout reel is decoded; at most one other setting is tried if the actual output misses a gate.

Search and final holdout each require mean VMAF ≥95 and fifth-percentile VMAF ≥90. The full MP4 **plus sidecars** must be at least 10% smaller than the source. These are initial calibration thresholds, not a claim about every scene. `optimize` leaves the source unchanged if no setting qualifies; a failed validation never publishes output.

`convert` runs the same search and holdout gates with no savings floor, so growth is allowed but bounded: it publishes only when the output, sidecars included, stays at or below 3× the source. That ceiling exists so a playability conversion cannot explode the way a fixed maximum-quality encode does. Measured on an M1 MacBook Air with Homebrew FFmpeg 9.0.2: a 47.5 s 592×1080 AV1 clip of 4,802,614 bytes converted at q=62 to 9,636,858 bytes (2.0×) with holdout mean 96.25 and p5 95.06, where the former fixed q=100 policy wrote 277,124,674 bytes (57×). A 78 s 810×1080 AV1 clip of 5,720,063 bytes had no qualifying setting below q=76, whose 25,713,115 video bytes are 4.5× the source; the ladder now has a 69 step, which measured mean 96.30 and p5 93.72 at 2.85× on that clip. Coarse quality steps, not the gate, are what push a conversion over the ceiling.

SDR scoring prefers installed VMAF v1 models, selecting the 1080p or 4K model and the high-frame-rate variant when appropriate. If unavailable, it uses the built-in SDR v0 model for that resolution. SDR samples are scored at their native resolution, at 10-bit precision. All sampled frames are scored.

HDR scoring requires a corresponding [Netflix HDR VMAF v1 model](https://github.com/Netflix/vmaf/blob/master/resource/doc/models_v1.md#hdr-models) and a standalone `vmaf` executable built with zimg; it does not fall back to an SDR model. PQ samples are passed to the scorer with their actual color tags. For BT.2020 HLG, FFmpeg's `zscale` maps both sample reels to 16-bit PQ for a 1,000 cd/m² reference display before scoring. That conversion applies only to the metric inputs; the output movie still uses HLG. Missing HDR tags and unavailable HDR scoring tools cause a refusal, not a retag or an SDR score.

Models are discovered under `share/libvmaf/model` relative to the resolved `vmaf` executable prefix and the system prefixes. To build the same HDR scorer used for the Mac validation, install `meson`, `ninja` and `zimg`, then:

```sh
git clone https://github.com/Netflix/vmaf.git
cd vmaf
git checkout 69c81c9f5d21a2dbc272d80bb0ddbe3dc6b94a06
prefix="$PWD/install"
meson setup build libvmaf --prefix "$prefix" --buildtype release \
  -Denable_zimg=true -Denable_tests=false -Denable_docs=false
meson compile -C build
meson install -C build
mkdir -p "$prefix/share/libvmaf"
ln -s "$PWD/model" "$prefix/share/libvmaf/model"
export PATH="$prefix/bin:$PATH"
```

For HLG, also put an FFmpeg build with `zscale` on `PATH` (for example, Homebrew `ffmpeg-full`). Regular Homebrew `ffmpeg` was sufficient for PQ but did not include `zscale` on the test host.

On the M4 Pro Mac, real end-to-end encodes of generated eight-second 640×360, 24 fps Main 10 fixtures passed hardware decode and independent HDR holdout with `hdr_vmaf_v1.1.8_3d0h`. Both retained their input transfer, BT.2020 primaries and matrix, and limited range.

| Input transfer | Holdout mean / p5 | Source → output bytes | Savings |
|---|---:|---:|---:|
| PQ | 97.19 / 95.86 | 3,950,937 → 2,055,562 | 48.0% |
| HLG | 97.80 / 96.69 | 3,940,252 → 2,365,096 | 40.0% |

The HLG run used an FFmpeg 8.0.1 build with `zscale` for the metric conversion and Homebrew FFmpeg 9.0.2 for the remaining work. Plain HLG output omits Dolby Vision metadata synthesized by VideoToolbox; sources detected as carrying Dolby Vision or dynamic HDR metadata are still refused. These synthetic checks qualify the scoring path, not thresholds for a real HDR film library.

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

Those initial checks also exercised in-place optimization and its idempotent rerun, multitrack conversion with a lossless subtitle sidecar, single-rate deinterlacing, and PQ/BT.2020 conversion with a required hardware decode.

## Follow-up Mac benchmark

On the same Mac and FFmpeg build, one warm-up per command was excluded, then five legacy/optimizer pairs were interleaved for each input. Every timed invocation started with a fresh copy of the same input and wrote a complete output. The long input was a four-minute 1280×720, 24 fps H.264/AAC excerpt of Blender's Big Buck Bunny (492,636,599 bytes); the short input was the same 60-second synthetic clip as above. The host used 2.04 CPU cores immediately before the batch (above the two-core idle gate), with one-minute load averages of 8.06 before and 4.91 after. These are busy-host measurements, not a quiet-host qualification.

| Input | Legacy median wall (range), s | Optimize median wall (range), s | Ratio | Median CPU, legacy / optimize, s | Output bytes, legacy / optimize | Optimize holdout mean / p5 |
|---|---:|---:|---:|---:|---:|---:|
| 60 s synthetic | 4.49 (4.48–4.50) | 10.49 (9.95–11.71) | **2.34×** | 12.01 / 25.11 | 10,959,480 / 19,180,995 | 96.32 / 95.34 |
| 240 s Big Buck Bunny | 13.80 (13.78–14.11) | 20.55 (20.19–24.54) | **1.49×** | 20.90 / 44.74 | 39,003,722 / 95,192,385 | 96.12 / 93.28 |

Verified outputs saved 80.0% and 80.7% against their respective inputs, using `vmaf_v1.0.16_3d0h`. The four-minute example was under 2× in this run; the short clip was not. The legacy output sizes are not quality-matched comparisons. The optimizer still scores every sampled frame and runs full integrity and structural checks.

In a separate instrumented run, short-clip candidate search took 2.63 s, the full encode took 2.50 s and final structural/integrity validation took 2.55 s. On the four-minute clip those stages took 3.02 s, 7.72 s and 7.17 s, respectively. First holdout reference extraction (0.72 s and 0.84 s) overlapped the full encode in both. Search is nearly fixed-cost here, while full encoding and integrity validation grow with duration.

## Other conversions

- `movies mkvtomp4` defaults to dry-run. With `--apply`, it copies MP4-compatible streams, converts compatible text subtitles, and extracts unsupported audio/subtitles into sidecars. All outputs are staged before publication; existing paths are preserved. Video AVFoundation cannot decode (MPEG-2, VP9, AV1, and the like) blocks the remux rather than producing an MP4 Apple players cannot open.
- `movies loudnorm` requests −16 LUFS and −1.5 dBTP. It measures integrated loudness and true peak with FFmpeg's null muxer, then applies a linear gain that lands integrated loudness on target without breaching −1.5 dBTP, bounded by the applicable peak limit. An input near target (|gain| < 0.1 dB) is left alone. Invalid measurements fail, and an existing output is skipped. Video AVFoundation cannot decode is refused, since the video is stream-copied and the output would not play in Apple players.
- `movies merge-srt DIR` replaces matched MP4/MKV containers with subtitle-bearing versions, then attempts to trash the merged SRT. It refuses video codecs AVFoundation cannot decode, since the merged container would not play in Apple players.
