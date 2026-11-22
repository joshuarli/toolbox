# Letterboxd movie library

The SQLite database defaults to `var/letterboxd/letterboxd.db` under the package's project root. `MOVIES_DATA_DIR` changes its parent directory. [paths.py](../src/tool/movies/paths.py) owns these paths.

Scraping and login use `shadowdriver`, a private local package that `uv sync` does not install. If you have a shadowdriver checkout, install it into the toolbox environment with `uv pip install -e ~/d/shadowdriver/py`. The managed browser profile is separate from your normal profile. Public film data is available logged out; rating statistics may be absent.

## Commands

| Command | Behavior |
|---|---|
| `seed diary.csv` | Adds film slugs from a Letterboxd diary/watchlist CSV export. |
| `seed-year YEAR` | Adds every film slug from Letterboxd's listing for that year; needs shadowdriver. |
| `scrape [slug]` | Enriches films and discovers films through person pages; an explicit slug disables discovery. SQLite stores unfinished work. |
| `search "title or director"` | Searches local film records. |
| `rename DIR` | Proposes filenames from the closest database match; `--apply` performs the renames. |
| `fetch-images` | Downloads missing poster/backdrop copies and converts them with `cwebp` under the data directory's `static/img`; placeholder posters are skipped. |
| `serve` | Serves film pages and movie/search/person APIs on port 8000. It binds 127.0.0.1 by default; `--host 0.0.0.0` exposes it, unauthenticated, to the network. |
| `login`, `kill` | Open the managed profile or stop its background browser process. |

Prefix commands with `uv run tool movies`. Use command help for crawl concurrency, live display, telemetry, and tab rotation options.

## Database behavior

[scraper.py](../src/tool/movies/scraper.py) creates and migrates the schema. Some detail columns contain compressed JSON; legacy year values may be text. [search.py](../src/tool/movies/search.py) owns the CLI search and its dirty-index tracking.

The web server shares the CLI's FTS index and checks its dirty marker on each search, applying the popularity filter at query time. Index and person cards are built with DOM APIs so scraped titles, credits and ratings render as text, and image links are limited to http(s) or site-relative paths. The person index rebuilds automatically when the enriched movie set changes. The crawl tracks attempted, in-flight, and retry-deferred work separately, so failed films stay resumable for the next run without blocking a drained graph from finishing. A person page whose film links do not appear, or whose readiness wait times out, stays unexpanded and is retried on a later run. Persisted enriched rows are retained across runs.
