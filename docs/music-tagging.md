# Music tagging and identity

`tool music tag FILE` fingerprints with `fpcalc`, queries AcoustID, and enriches the selected recording/release candidate from MusicBrainz. No fingerprint match triggers a search using existing tags and then a normalized filename. A selected release, medium, and track constrain enrichment; the tool does not silently choose the first release.

The typed [Metadata model](../src/tool/music/metadata.py) uses Picard field names: optional strings and multi-value string lists. [tags.py](../src/tool/music/tags.py) alone maps them to container tags. The API modules own MusicBrainz and AcoustID JSON parsing.

## Identity and writing

| Model field | Meaning | Vorbis / ID3 / MP4 |
|---|---|---|
| `musicbrainz_recordingid` | Recording MBID | `MUSICBRAINZ_TRACKID` / `UFID:http://musicbrainz.org` / `MusicBrainz Track Id` |
| `musicbrainz_trackid` | Selected release-track MBID | `MUSICBRAINZ_RELEASETRACKID` / `TXXX:MusicBrainz Release Track Id` / `MusicBrainz Release Track Id` |
| `musicbrainz_albumid` | Release MBID | `MUSICBRAINZ_ALBUMID` / `TXXX:MusicBrainz Album Id` / `MusicBrainz Album Id` |
| `musicbrainz_releasegroupid` | Release-group MBID | `MUSICBRAINZ_RELEASEGROUPID` / `TXXX:MusicBrainz Release Group Id` / `MusicBrainz Release Group Id` |
| `musicbrainz_artistid` | Track artist-credit MBIDs | `MUSICBRAINZ_ARTISTID` / `TXXX:MusicBrainz Artist Id` / `MusicBrainz Artist Id` |
| `musicbrainz_albumartistid` | Release artist-credit MBIDs | `MUSICBRAINZ_ALBUMARTISTID` / `TXXX:MusicBrainz Album Artist Id` / `MusicBrainz Album Artist Id` |
| `musicbrainz_workid` | Associated work MBIDs | See the adapter's format mappings. |
| `acoustid_id`, `acoustid_fingerprint` | AcoustID result and Chromaprint fingerprint | Vorbis uppercase / ID3 `TXXX:Acoustid Id` and `TXXX:Acoustid Fingerprint` / MP4 `Acoustid Id` and `Acoustid Fingerprint` |

Tag I/O supports FLAC, Ogg Vorbis/FLAC, Opus, MP3, and MP4/M4A. Writes are populated-field patches with one narrow exception: an explicit identity transition also *clears* dependent identity the new selection does not establish. Same-identity enrichment and unrelated tags are untouched. A changed recording invalidates dependent recording (artist credits, work, ISRCs, credits) and release identity; a changed release invalidates the release MBIDs, track MBID, album artist IDs, and release-edition fields (date, country, type, status, media, labels, catalog numbers, barcode). Descriptive album/title/track text is always kept as a hint, so a file that lost its release match stays searchable for `resolve`. After writing, the file is read back to verify every field persisted and every cleared field is gone; a mismatch aborts with an error instead of silently publishing a contradictory file. After writing, `tag` renames to the selected title if that path is free.

Completeness requires title, artist, and recording MBID. A claimed album also requires release and release-group MBIDs. Optional labels/ISRCs do not force more lookups. `--force` refreshes tags; `--read` prints them offline.

## Batch matching

`autotag` skips complete files and accepts unambiguous fingerprint matches. Conflicting strong matches require exact title/artist agreement. Name-search fallback requires an exact title/artist, a top search score, and duration within the larger of three seconds or 2%. Missing tags may be supplied by an `Artist - Title` filename. Name matches are written at recording level and marked in the output.

`resolve` browses the recording's releases and prefers album-title and track-position matches. A sole release group can supply an absent album or replace a mismatching album tag. Edition preference is official release, existing media/country/date hints, then Digital Media and Worldwide. Complete recording-only files can still gain an album.

`match-album` requires one album/artist across pending files and a release whose track count fits. Complete files are excluded. Partial folders additionally require title agreement. Mapping uses normalized titles first, then disc/track numbers. Ambiguous groups or incomplete mappings write nothing; after acceptance, per-file enrichment and writes are sequential and may stop after partial progress.

Enrichment makes one release lookup, or one recording lookup without a selected release. Recoverable enrichment failures can still write the candidate with a warning. Non-success HTTP statuses raise `HttpStatusError` and are translated to `MusicBrainzRequestError`, so an outage is reported as a request failure rather than an empty result set.

`tag` and `autotag` need `fpcalc` and `ACOUSTID_API_KEY`, read using `vault get ACOUSTID_API_KEY` when unset. MusicBrainz needs no key. Historical library measurements and owner decisions are in [the curation handoff](music-tagging-handoff.md).
