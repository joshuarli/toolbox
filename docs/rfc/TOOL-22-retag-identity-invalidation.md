# TOOL-22: Retag identity invalidation

Status: draft

## Summary

Keep populated-field patching for updates within the same identity. When a user changes the recording or release, clear dependent identity that the new selection does not establish. Preserve unrelated user metadata and artwork.

## Motivation

[Tagging](../../src/tool/music/tag.py) can choose a new bare recording, while the [tag adapter](../../src/tool/music/tags.py) writes only populated fields. Old release, release-group, and release-track IDs therefore survive. A generated FLAC retagged through the real orchestration retained those old IDs alongside its new recording and passed [Metadata.is_complete](../../src/tool/music/metadata.py).

The repository explicitly requires populated-field writes. Identity invalidation needs a narrow contract exception rather than silently changing every missing field into a deletion.

## Design

Represent a tag update as populated values plus explicit fields to clear. Keep missing, unchanged, and cleared distinct. The format adapter remains the only owner of Vorbis, ID3, and MP4 key mappings.

The tagging operation compares the current identity with the selected/enriched identity and computes invalidation. A changed recording invalidates old dependent recording/release identity not supplied or verified by the new selection. A changed release invalidates old release-track, release-group, and release-specific identity not established for that release.

Apply clears and writes through the adapter, then read back enough identity to verify coherence. List cleared fields in the confirmation diff. Ordinary enrichment of the same recording/release remains a patch. An absent optional field alone never clears user data.

If descriptive album text remains but release identity was cleared, the existing completeness rule should leave the file unresolved for release selection. Keep explicit owner-supplied release/medium/track choices and prevent enrichment from substituting another edition.

Use generated audio fixtures to cover changed recording, changed release on the same recording, same-identity enrichment, and a failed enrichment. Verify read-back IDs and preservation of artwork and unrelated tags across supported formats.

## Alternatives considered

- Clear every absent field. This destroys user metadata on partial service responses and violates the existing patch contract.
- Keep all old IDs and warn. The file still appears complete and later automation skips it.
- Clear only the release-track ID. Stale release/group IDs can still make an incompatible file appear complete.
- Make the adapter infer identity transitions. The adapter should map formats; selection policy belongs to the tagging operation.

## Open questions

When a changed recording has no selected release, retain descriptive album/track text as unresolved hints, or clear it too? Recommend retaining descriptive text while clearing incompatible identity.

## Decision

Pending owner decision on descriptive metadata. The required invariant is that new recording identity cannot inherit unrelated old release identity merely because an enrichment field is absent.
