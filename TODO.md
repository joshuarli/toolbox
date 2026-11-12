Prefix: TOOL
Next: 26

# Backlog: tool









### TOOL-25 · P2 · Crawl bookkeeping prevents completion and can starve later films

- **Area:** Concurrency
- **Where:** `src/tool/movies/scraper.py:819`, `src/tool/movies/scraper.py:1033`, `src/tool/movies/scraper.py:1040`, `src/tool/movies/scraper.py:1060`, `src/tool/movies/scraper.py:1191`
- **Problem:** claimed means attempted-this-run and never releases successful or failed slugs, but discovery treats it as in-flight work. After any film is claimed, a drained graph cannot satisfy pending==0 and not claimed; workers wait for discovery_done and discovery keeps sleeping. Calling the actual discovery loop on an in-memory DB with one finished film, no people, and that finished slug in claimed did not signal completion before a bounded cancellation. In addition, claim reads only the first 100 pending rows before excluding attempted slugs, so 100 failed early rows hide later unattempted work. A second probe ran the real scrape_from_args with 101 pending rows and a controlled browser edge: after the first 100 page failures it waited without ever attempting film-100.
- **Recommendation:** Separate attempted, in-flight, and retry-deferred state. Signal drain when no eligible films, in-flight work, or expandable people remain; retain failed rows for the next run without counting them as active. Exclude attempted work before applying the pending limit, and ensure discovery failure wakes/cancels its dependents. Cover normal drain, one failed film, and more than 100 attempted failures with controlled browser/clock boundaries.
- **Fix with:** lifecycle-concurrency
- **Effort:** M

