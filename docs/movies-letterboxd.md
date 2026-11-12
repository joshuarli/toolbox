# Letterboxd movie library

The SQLite database defaults to `var/letterboxd/letterboxd.db` under the package's project root. `MOVIES_DATA_DIR` changes its parent directory. [paths.py](../src/tool/movies/paths.py) owns these paths.

Scraping and login use the optional `shadowdriver` integration from the adjacent checkout (`uv sync --extra browser`). The managed browser profile is separate from your normal profile. Public film data is available logged out; rating statistics may be absent.

## Commands

| Command | Behavior |
|---|---|
| `seed diary.csv` | Adds film slugs from a Letterboxd diary/watchlist CSV export. |
| `scrape [slug]` | Enriches films and discovers films through person pages; an explicit slug disables discovery. SQLite stores unfinished work. |
| `search "title or director"` | Searches local film records. |
| `rename DIR` | Proposes filenames from the closest database match; `--apply` performs the renames. |
| `fetch-images` | Downloads missing poster/backdrop copies and converts them with `cwebp` under the data directory's `static/img`; placeholder posters are skipped. |
| `serve` | Serves film pages and movie/search/person APIs on port 8000. The default host binds all interfaces; use `--host 127.0.0.1` for local access. |
| `login`, `kill` | Open the managed profile or stop its background browser process. |

Prefix commands with `uv run tool movies`. Use command help for crawl concurrency, live display, telemetry, and tab rotation options.

## Database behavior

[scraper.py](../src/tool/movies/scraper.py) creates and migrates the schema. Some detail columns contain compressed JSON; legacy year values may be text. [search.py](../src/tool/movies/search.py) owns the CLI search and its dirty-index tracking.

The web server maintains a separate person cache and another writer for the same FTS table. Its search index can remain stale after edits, even across a restart. The crawl's current claimed-work bookkeeping can also prevent a drained crawl from finishing. These defects are tracked in [TODO.md](../TODO.md); persisted enriched rows are retained across runs.
