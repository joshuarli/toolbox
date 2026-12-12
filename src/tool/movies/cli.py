import argparse
import sqlite3
from pathlib import Path

import uvloop

from tool.help import CommandParser
from tool.movies import (
    encode,
    fetch_images,
    generate_movie_library,
    loudnorm,
    merge_srt,
    mkvtomp4,
    scan_encodes,
    scraper,
    serve,
    verified_movie,
)
from tool.movies.rename import apply_rename, collect_media, propose_rename
from tool.movies.search import (
    _blob,
    _name,
    confidence_breakdown,
    match_confidence,
    search,
)

R = "\033[0m"
B = "\033[1m"
D = "\033[2m"
CY = "\033[36m"
BW = "\033[97m"
BC = "\033[96m"
BY = "\033[93m"
BG = "\033[92m"
BR = "\033[91m"


def _cc(pct: int) -> str:
    if pct >= 80:
        return BG
    if pct >= 50:
        return BY
    return BR


def _fmt_conf(query_title: str, query_year: int | None, row: sqlite3.Row) -> str:
    bd = confidence_breakdown(query_title, query_year, row)
    pct = match_confidence(query_title, query_year, row)
    cc = _cc(pct)

    tc = BG if bd["title"] >= 80 else (BY if bd["title"] >= 50 else BR)
    title_part = f"{D}title{R} {tc}{bd['title']}{R}"

    if bd["year"] is not None:
        yc = BG if bd["year"] else BR
        ys = "✓" if bd["year"] else "✗"
        year_part = f"{D}year{R} {yc}{ys}{R}"
    else:
        year_part = None

    pop_part = f"{D}pop {bd['pop']}{R}"
    parts = [title_part] + ([year_part] if year_part is not None and year_part else []) + [pop_part]
    breakdown = f"  {D}·{R}  ".join(parts)
    return f"{cc}{B}[{pct}%]{R}  {breakdown}"


def cmd_search(args: argparse.Namespace) -> None:
    results = search(args.query)
    if not results:
        print("No results.")
        return
    for i, row in enumerate(results):
        if i:
            print()
        alt = f"  {D}/{R} {D}{row['alt_title']}{R}" if row["alt_title"] else ""
        rating = f"  {BY}★ {row['rating']:.1f}{R}  {D}({row['rating_count']:,}){R}" if row["rating"] else ""
        dirs = ", ".join(_name(s) for s in _blob(row["directors"]))
        director = f"  {D}dir.{R} {CY}{dirs}{R}" if dirs else ""
        print(f"{B}{BW}{row['title']}{R}{alt}  {BC}({row['year']}){R}{rating}{director}")
        print(f"  {D}https://letterboxd.com/film/{row['slug']}/{R}")
        print(f"  {_fmt_conf(args.query, None, row)}")


def cmd_rename(args: argparse.Namespace) -> None:
    dry_run = not args.apply
    if dry_run:
        print(f"{D}DRY RUN — pass --apply to rename{R}\n")

    paths: list[Path] = []
    for target in args.path:
        paths.extend(collect_media(Path(target)))

    if not paths:
        print("No media files found.")
        return

    n_rename = 0
    n_skip = 0
    n_error = 0

    for path in paths:
        new_path, _match, _year, err = propose_rename(path)

        if err == "already correctly named":
            n_skip += 1
            continue

        if (err is not None and err) or new_path is None:
            print(f"  {BR}✗{R} {D}{path.name}{R}  {BR}{err or 'unknown error'}{R}")
            n_error += 1
            continue

        if not dry_run:
            rename_err = apply_rename(path, new_path)
            if rename_err is not None and rename_err:
                print(f"  {BR}✗{R} {D}{path.name}{R}  {BR}{rename_err}{R}")
                n_error += 1
                continue

        print(f"  {D}{path.name}{R}  {D}→{R}  {B}{BW}{new_path.name}{R}")
        n_rename += 1

    total = len(paths)
    skipped = f", {D}{n_skip} already correct{R}" if n_skip else ""
    errors = f", {BR}{n_error} error{'s' if n_error != 1 else ''}{R}" if n_error else ""
    action = "would be renamed" if dry_run else "renamed"
    print(f"\n{D}{total} file{'s' if total != 1 else ''} scanned{R}, {BG}{n_rename} {action}{R}{skipped}{errors}")


def cmd_encode(args: argparse.Namespace) -> None:
    try:
        encode.run_from_args(args)
    except ValueError as e:
        args.parser.error(str(e))


def cmd_verified(args: argparse.Namespace) -> None:
    try:
        if args.movies_cmd == "inspect":
            verified_movie.inspect(args.path)
        elif args.movies_cmd == "compare":
            verified_movie.compare(args.original, args.candidate)
        else:
            verified_movie.process_paths(
                args.paths, optimize=args.movies_cmd == "optimize", in_place=getattr(args, "in_place", False),
            )
    except (OSError, RuntimeError, ValueError) as error:
        raise SystemExit(str(error)) from error


def cmd_loudnorm(args: argparse.Namespace) -> None:
    for file in args.file:
        loudnorm.normalize(file)


def cmd_scan(args: argparse.Namespace) -> None:
    scan_encodes.run_from_args(args)


def cmd_scrape(args: argparse.Namespace) -> None:
    try:
        uvloop.run(scraper.scrape_from_args(args))
    except KeyboardInterrupt:
        pass


def cmd_serve(args: argparse.Namespace) -> None:
    try:
        serve.run(args.host, args.port)
    except KeyboardInterrupt:
        pass


def cmd_fetch_images(args: argparse.Namespace) -> None:
    fetch_images.run(workers=args.workers)


def cmd_login(_args: argparse.Namespace) -> None:
    try:
        uvloop.run(scraper.login())
    except KeyboardInterrupt:
        pass


def cmd_kill(_args: argparse.Namespace) -> None:
    try:
        uvloop.run(scraper.kill_browser())
    except KeyboardInterrupt:
        pass


def cmd_mkvtomp4(args: argparse.Namespace) -> None:
    for file in args.file:
        mkvtomp4.run(Path(file), apply=args.apply, dest=args.dest)


def cmd_merge_srt(args: argparse.Namespace) -> None:
    merge_srt.merge_all(args.directory)


def _add_encode_parser(sub: argparse._SubParsersAction[CommandParser]) -> None:
    p = sub.add_parser(
        "encode", example="tool movies encode hq movie.mkv",
        help="legacy preset encoder; use optimize or convert for verified output",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    p.add_argument("preset", choices=encode.PRESETS.keys(), help="encoding preset")
    p.add_argument("paths", nargs="+", type=Path, help="files or directories to encode")
    p.add_argument(
        "--hdr-policy",
        choices=("abort", "retag", "tonemap"),
        default="abort",
        help="how to handle HDR-tagged sources",
    )
    p.add_argument(
        "--no-crop",
        action="store_true",
        help="disable automatic black-border detection and cropping",
    )
    p.add_argument(
        "-y",
        "--yes",
        action="store_true",
        help="force encoding sources that would otherwise be skipped as already decent",
    )
    p.add_argument(
        "--delete",
        action="store_true",
        help="delete the source only after structural, fidelity and savings checks",
    )
    p.add_argument(
        "--in-place",
        dest="in_place",
        action="store_true",
        help="replace the source MP4 only after structural, fidelity and savings checks",
    )
    p.add_argument(
        "--tmp-dir",
        type=Path,
        help="scratch directory for destructive encodes; defaults to staging beside the destination",
    )
    p.add_argument(
        "--progress",
        choices=("auto", "live", "plain"),
        default="auto",
        help="progress renderer; live forces ANSI in-place updates",
    )
    p.set_defaults(handler=cmd_encode, parser=p)


def configure_parser(parser: argparse.ArgumentParser) -> None:
    parser.description = "Encode/audit video files and manage a Letterboxd-backed movie library. MOVIES_DATA_DIR overrides the movie data directory."
    sub = parser.add_subparsers(dest="movies_cmd", required=True, parser_class=CommandParser)

    p_optimize = sub.add_parser(
        "optimize", example="tool movies optimize ~/Movies", help="save space only after measuring output fidelity",
    )
    p_optimize.add_argument("paths", nargs="+", type=Path, help="movie files or directories")
    p_optimize.add_argument("--in-place", action="store_true", help="replace verified MP4 inputs instead of writing siblings")
    p_optimize.set_defaults(handler=cmd_verified)

    p_convert = sub.add_parser(
        "convert", example="tool movies convert movie.mkv", help="make a fidelity-measured hardware-validated Apple-native MP4; permits growth",
    )
    p_convert.add_argument("paths", nargs="+", type=Path, help="movie files or directories")
    p_convert.set_defaults(handler=cmd_verified)

    p_inspect = sub.add_parser("inspect", example="tool movies inspect movie.mp4", help="report tracks, color and Apple delivery compatibility")
    p_inspect.add_argument("path", type=Path, help="movie file")
    p_inspect.set_defaults(handler=cmd_verified)

    p_compare = sub.add_parser("compare", example="tool movies compare original.mp4 optimized.mp4", help="measure sampled VMAF and size")
    p_compare.add_argument("original", type=Path, help="reference movie")
    p_compare.add_argument("candidate", type=Path, help="movie to score against the reference")
    p_compare.set_defaults(handler=cmd_verified)

    _add_encode_parser(sub)

    p_mkvtomp4 = sub.add_parser(
        "mkvtomp4", example="tool movies mkvtomp4 movie.mkv", help="remux supported MKV streams to MP4 and extract unsupported streams"
    )
    p_mkvtomp4.add_argument("file", nargs="+", type=Path, help="MKV file(s) to remux")
    p_mkvtomp4.add_argument("--apply", action="store_true", help="actually remux (default is dry run)")
    p_mkvtomp4.add_argument("--dest", default=None, help="output directory (default: same as source)")
    p_mkvtomp4.set_defaults(handler=cmd_mkvtomp4)

    p_loudnorm = sub.add_parser("loudnorm", example="tool movies loudnorm movie.mp4", help="normalize audio loudness to -16 LUFS")
    p_loudnorm.add_argument("file", nargs="+", type=Path, help="files to normalize")
    p_loudnorm.set_defaults(handler=cmd_loudnorm)

    p_scan = sub.add_parser("scan", example="tool movies scan .", help="scan movie files for encode quality issues")
    p_scan.add_argument("paths", nargs="*", type=Path, default=[Path(".")], help="files or directories to scan")
    p_scan.set_defaults(handler=cmd_scan)

    p_search = sub.add_parser("search", example="tool movies search Alien", help="search the Letterboxd DB")
    p_search.add_argument("query", help="title to search for")
    p_search.set_defaults(handler=cmd_search)

    p_rename = sub.add_parser("rename", example="tool movies rename movie.mkv", help="rename video/subtitle files using DB lookup")
    p_rename.add_argument("path", nargs="+", help="file(s) or directories to rename")
    p_rename.add_argument("--apply", action="store_true", help="actually rename (default is dry run)")
    p_rename.set_defaults(handler=cmd_rename)

    p_scrape = sub.add_parser("scrape", example="tool movies scrape alien", help="scrape Letterboxd metadata into the DB")
    p_scrape.add_argument("slug", nargs="?", help="film slug; omit to scrape the library")
    p_scrape.add_argument(
        "--concurrency", type=int, default=2, help="enrichment workers (plus one discovery tab in full mode)"
    )
    p_scrape.add_argument("--live", action="store_true", help="run headed Chromium for debugging")
    p_scrape.add_argument("--telemetry", action="store_true", help="print periodic Chromium/page telemetry")
    p_scrape.add_argument(
        "--rotate-tabs-every",
        type=int,
        default=0,
        help="replace each scraper tab after this many attempts (0 disables rotation)",
    )
    p_scrape.set_defaults(handler=cmd_scrape)

    p_seed = sub.add_parser("seed", example="tool movies seed diary.csv", help="seed film slugs from a Letterboxd diary/watchlist CSV export")
    p_seed.add_argument("csv", help="export CSV containing Letterboxd URIs")
    p_seed.set_defaults(handler=lambda args: scraper.seed(args.csv))

    p_seed_year = sub.add_parser("seed-year", example="tool movies seed-year 2026", help="seed every film slug from a Letterboxd year listing")
    p_seed_year.add_argument("year", type=int, help="e.g. 2026")
    p_seed_year.set_defaults(handler=lambda args: uvloop.run(scraper.seed_year(args.year)))

    p_login = sub.add_parser(
        "login", example="tool movies login",
        help="log in to Letterboxd in headed Chromium (optional; only rating stats need it)",
    )
    p_login.set_defaults(handler=cmd_login)

    p_kill = sub.add_parser("kill", example="tool movies kill", help="stop the isolated Chromium browser")
    p_kill.set_defaults(handler=cmd_kill)

    p_merge_srt = sub.add_parser("merge-srt", example="tool movies merge-srt movies", help="merge sidecar .srt files into .mp4/.mkv containers")
    p_merge_srt.add_argument("directory", type=Path, help="directory containing .mp4 and .srt pairs")
    p_merge_srt.set_defaults(handler=cmd_merge_srt)

    p_library = sub.add_parser("generate-library", example="tool movies generate-library generate movies", help="generate or fetch static movie-library metadata")
    library_sub = p_library.add_subparsers(dest="library_cmd", required=True, parser_class=CommandParser)
    p_library_generate = library_sub.add_parser("generate", example="tool movies generate-library generate movies", help="generate the HTML movie library page")
    p_library_generate.add_argument("dir", help="movie library directory")
    p_library_generate.set_defaults(handler=lambda args: generate_movie_library.run_generate(args.dir))
    p_library_fetch = library_sub.add_parser("fetch", example="tool movies generate-library fetch Alien", help="fetch metadata for a specific movie")
    p_library_fetch.add_argument("query", help="movie title to fetch")
    p_library_fetch.set_defaults(handler=lambda args: generate_movie_library.run_fetch(args.query))

    p_serve = sub.add_parser("serve", example="tool movies serve", help="serve the Letterboxd library web UI")
    p_serve.add_argument("--host", default="127.0.0.1", help="bind address; use 0.0.0.0 for LAN access (default: 127.0.0.1)")
    p_serve.add_argument("--port", type=int, default=8000, help="bind port (default: 8000)")
    p_serve.set_defaults(handler=cmd_serve)

    p_fetch_images = sub.add_parser(
        "fetch-images", example="tool movies fetch-images", help="download poster/backdrop images missing local copies (needs cwebp)"
    )
    p_fetch_images.add_argument("--workers", type=int, default=8, help="download workers (default: 8)")
    p_fetch_images.set_defaults(handler=cmd_fetch_images)


def build_parser() -> argparse.ArgumentParser:
    """Standalone ``movies`` parser, for direct testing outside the ``tool`` CLI."""
    parser = argparse.ArgumentParser(prog="movies")
    configure_parser(parser)
    return parser
