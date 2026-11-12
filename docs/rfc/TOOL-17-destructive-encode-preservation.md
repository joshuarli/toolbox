# TOOL-17: Destructive encode preservation

Status: draft

## Summary

Destructive movie encoding needs an explicit preservation plan and a publication transaction. A preset may deliberately change compression, dimensions, or HDR policy, but implicit track defaults must not authorize losing the only copy of content.

Keep the existing distinction between `--delete` and `--in-place`. The former requires its heuristic score improvement; the latter intentionally permits size-oriented replacement without that score gate. Both need structural validation and safe publication.

## Motivation

At the reviewed revision, noninteractive selection keeps the first audio track and English text subtitles. The destructive validator checks that selected subset, so omitted tracks disappear without a deliberate discard choice. A real `x265-hq --delete --no-crop` run on a four-second MPEG-2 MKV with a French SRT track exited successfully, deleted the source, and produced no subtitles.

Other proven gaps share this boundary. Both destructive modes unlink before moving their replacement, same-stem inputs can overwrite each other's outputs, and the score validator accepted a deliberately shortened one-second candidate for a four-second source. That counterexample proves the validator's blind spot; it does not establish spontaneous truncation of a healthy source.

The relevant owners are [track selection and encoding](../../src/tool/movies/encode.py) and [crop detection](../../src/tool/movies/crop.py). Publication must also preserve the stronger behavior already present in [mkvtomp4](../../src/tool/movies/mkvtomp4.py).

## Design

Build one immutable plan before writes. It records the complete source inventory, selected and explicitly discarded tracks, transformations, expected output properties, and every final path. Distinguish an explicit selection from a default caused by noninteractive input.

For destructive operation, preserve required tracks in the container or verified sidecars. Refuse the operation when a required stream has no supported representation. Explicit discard choices must name the affected tracks and appear in the plan. Do not interpret `--yes` as permission to bypass preservation.

Validate the encoded media against that plan before changing source ownership. Check selected track identity, per-stream timeline coverage with codec-appropriate tolerance, expected geometry/cadence after declared transforms, and decode integrity. Check sidecar contents as well as their existence. A higher codec/bitrate score does not establish fidelity or completeness.

Stage every artifact under a unique owner. If scratch is on another filesystem, finish copying into destination-local staging while the source remains intact. Validate the batch's output paths before encoding and use no-clobber publication for new MP4s and sidecars. Rollback may remove only artifacts created by this operation.

For `--in-place`, atomically replace the original path after required sidecars are ready; never unlink it first. For `--delete`, publish and durably finalize the replacement set before unlinking the source. Cancellation and I/O failure must leave the original or a committed replacement available at every boundary.

Keep bounded crop sampling, but veto an automatic crop contradicted by credible larger active-image observations. A default crop must not remove image area the detector has observed.

Acceptance scenarios should use small real media and injected filesystem failures: a foreign-language subtitle, multiple audio tracks, mixed aspect ratios, a shortened candidate, same-stem inputs, a preexisting sidecar, and interruption or disk-full failure during publication.

## Alternatives considered

- Document current defaults only. This leaves implicit noninteractive behavior able to authorize permanent loss.
- Require a perceptual-quality benchmark for every replacement. This does not solve missing tracks or unsafe publication and adds a separate cost/policy decision.
- Require the score gate for `--in-place`. This reverses its intentional size-oriented behavior without establishing integrity.
- Add a full transaction database. Destination-local staging, source-last deletion, and ownership-aware cleanup should be sufficient for this CLI; introduce durable recovery state only if those boundaries cannot meet a concrete requirement.

## Open questions

1. Should noninteractive destructive mode preserve every supported track automatically, or refuse any source needing a track decision? Recommend preserving supported tracks and refusing unsupported tracks unless discard is explicit.
2. Should destructive `x265-hq` permit implicit chroma/depth reduction? It currently converts 4:4:4 to 4:2:0. Recommend preserving the source format when supported or requiring an explicit conversion choice; non-destructive preset behavior can remain unchanged.

## Decision

Pending owner decision on track and software-format policy. Publication ordering, destination ownership, and completeness checks can be repaired independently. Implementation should update this contract and remove this RFC when its durable rules are represented in the code and encoding guide.
