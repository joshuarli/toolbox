Prefix: TOOL
Next: 26

# Backlog: tool




### TOOL-19 · P1 · Autotag deletes originals after accepting unrelated existing outputs

- **Area:** Data
- **Where:** `src/tool/music/autotag.py:63`, `src/tool/music/autotag.py:85`, `src/tool/music/transcode.py:41`, `tests/music/test_autotag.py:125`
- **Problem:** _remux returns any existing same-stem output. With --delete-source, process accepts it when probe_audio sees an audio header and then removes the original; provenance and duration are not compared. Real FFmpeg/Mutagen proof: explicitly process song.webm containing 2.008 seconds of 440 Hz audio beside an unrelated complete-tagged song.opus containing 0.306 seconds of 880 Hz audio. process(delete_source=True) returned already-complete/remuxed=True, deleted the WebM, and left the unrelated Opus unchanged without conversion or network access. The current test blesses this path with empty files and a mocked probe.
- **Recommendation:** Distinguish newly created owned remuxes from reused outputs and refuse deletion of a source based only on a preexisting path. Verify intended audio provenance and full coverage before deletion. Replace the shallow regression with two distinct real recordings and a preexisting same-stem target; retain the original on ambiguity.
- **Fix with:** os-boundaries
- **Effort:** M



### TOOL-21 · P2 · Loudnorm treats a residual offset as the source normalization gain

- **Area:** Errors
- **Where:** `src/tool/movies/loudnorm.py:32`, `src/tool/movies/loudnorm.py:71`, `src/tool/movies/loudnorm.py:107`, `src/tool/movies/loudnorm.py:169`, `tests/movies/test_loudnorm.py:36`
- **Problem:** measure_gain returns FFmpeg target_offset as the entire gain for the original signal, and normalize treats a near-zero value as already normalized. A real five-second WAV generated with `sine=frequency=1000:duration=5,volume=0.01` measured -61.05 LUFS while target_offset was +0.03 dB. Actual normalize printed target -16 LUFS and 'Already at target loudness', then emitted no output. The mocked happy-path test assumes target_offset happens to equal desired gain and misses this boundary.
- **Recommendation:** Use the measured statistics in a genuine second-pass loudnorm filter, or calculate an explicitly peak-limited linear gain from input integrated loudness and true peak. Decide whether to skip from input measurements. Remeasure quiet and loud real outputs against the target and ceiling; follow [FFmpeg's measured-input contract](https://ffmpeg.org/ffmpeg-filters.html#loudnorm).
- **Fix with:** root-cause
- **Effort:** S


### TOOL-22 · P2 · Retagging a recording retains incompatible old release identity

- **Area:** Data
- **Where:** `src/tool/music/tag.py:439`, `src/tool/music/tags.py:284`, `src/tool/music/metadata.py:86`
- **Problem:** A forced selection of a different bare recording writes populated new fields but leaves the previous release, release-group, and release-track IDs. The file then passes is_complete and later automation skips its contradictory identity. Proven through real tag.run, enrichment, Mutagen I/O, and rename on a generated FLAC, with fingerprint/network/UI edges substituted: new recording saved with old release IDs; is_complete=True. Preserving optional user fields is intentional, but preserving dependent identity across an identity change is not coherent.
- **Recommendation:** Keep patch behavior for same-identity enrichment and unrelated tags; explicitly invalidate incompatible dependent IDs when recording or release changes. Own policy in the tagging operation and clear/write format fields only through tags.py. Add read-back coherence tests and settle the narrow exception to populated-only writes in the linked RFC.
- **Fix with:** make-invalid-states-unrepresentable
- **Effort:** M
- **Design:** [Retag identity invalidation](docs/rfc/TOOL-22-retag-identity-invalidation.md)


### TOOL-23 · P2 · HTTP error bodies become successful MusicBrainz search results

- **Area:** Errors
- **Where:** `src/tool/music/http.py:86`, `src/tool/music/http.py:102`, `src/tool/music/http.py:104`, `src/tool/music/api/musicbrainz.py:53`, `src/tool/music/api/musicbrainz.py:294`
- **Problem:** Session.request returns HTTP error status/body deliberately, but get discards the status and get_json parses the error body as success. A composed probe substituting only the external HTTP opener with a 503 JSON response made real MusicBrainz search return [] and enrichment raise unhandled KeyError('id') instead of MusicBrainzRequestError. An outage/rate limit is thus misreported as no matches or escapes typed failure handling. Existing tests mock get_json directly and miss this composition.
- **Recommendation:** Reject non-success statuses in convenience response methods or make adapters explicitly inspect them before parsing. Preserve low-level request's status-return contract for callers such as Cover Art Archive that already distinguish 404 and service failure. Cover valid JSON error bodies through the real transport-to-adapter path.
- **Fix with:** error-model
- **Effort:** S


### TOOL-24 · P2 · Movie web and CLI search compete over one stale FTS index

- **Area:** Data
- **Where:** `src/tool/movies/serve.py:430`, `src/tool/movies/serve.py:441`, `src/tool/movies/serve.py:519`, `src/tool/movies/serve.py:538`, `src/tool/movies/search.py:169`, `src/tool/movies/search.py:230`
- **Problem:** The CLI builds movie_fts for all enriched films using dirty triggers, while serve rebuilds the same table for liked_by>=100 using count alone and an in-process _fts_ready flag. A real SQLite probe built two CLI rows, then serve reduced the index to one while the dirty marker stayed clean. Updating that film's title set dirty=1, but the running server and a restarted server both kept the old title because row count was unchanged. Conversely, a CLI rebuild changes server index membership and API search has no corresponding popularity filter. Two owners disagree on contents and invalidation.
- **Recommendation:** Use one canonical index owner and freshness protocol; apply the web popularity filter at query time. Reuse the existing dirty-state transaction instead of count-only and lifetime flags. Cover same-count edits and alternating CLI/web access; invalidate the person cache on relevant changes too.
- **Fix with:** single-source-of-truth
- **Effort:** M


### TOOL-25 · P2 · Crawl bookkeeping prevents completion and can starve later films

- **Area:** Concurrency
- **Where:** `src/tool/movies/scraper.py:819`, `src/tool/movies/scraper.py:1033`, `src/tool/movies/scraper.py:1040`, `src/tool/movies/scraper.py:1060`, `src/tool/movies/scraper.py:1191`
- **Problem:** claimed means attempted-this-run and never releases successful or failed slugs, but discovery treats it as in-flight work. After any film is claimed, a drained graph cannot satisfy pending==0 and not claimed; workers wait for discovery_done and discovery keeps sleeping. Calling the actual discovery loop on an in-memory DB with one finished film, no people, and that finished slug in claimed did not signal completion before a bounded cancellation. In addition, claim reads only the first 100 pending rows before excluding attempted slugs, so 100 failed early rows hide later unattempted work. A second probe ran the real scrape_from_args with 101 pending rows and a controlled browser edge: after the first 100 page failures it waited without ever attempting film-100.
- **Recommendation:** Separate attempted, in-flight, and retry-deferred state. Signal drain when no eligible films, in-flight work, or expandable people remain; retain failed rows for the next run without counting them as active. Exclude attempted work before applying the pending limit, and ensure discovery failure wakes/cancels its dependents. Cover normal drain, one failed film, and more than 100 attempted failures with controlled browser/clock boundaries.
- **Fix with:** lifecycle-concurrency
- **Effort:** M

