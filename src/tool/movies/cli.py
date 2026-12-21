import argparse
from pathlib import Path

from tool.help import CommandParser
from tool.movies.presets import PRESETS


def cmd_encode(args: argparse.Namespace) -> None:
    from tool.movies import encode

    try:
        encode.run_from_args(args)
    except ValueError as e:
        args.parser.error(str(e))


def cmd_prepare(args: argparse.Namespace) -> None:
    from tool.movies import prepare

    try:
        prepare.prepare_paths(args.paths, prepare.X265 if args.ffmpeg_only else prepare.VIDEOTOOLBOX)
    except (OSError, RuntimeError, ValueError) as error:
        raise SystemExit(str(error)) from error


def cmd_verified(args: argparse.Namespace) -> None:
    from tool.movies import verified_movie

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
    from tool.movies import loudnorm

    for file in args.file:
        loudnorm.normalize(file)


def cmd_scan(args: argparse.Namespace) -> None:
    from tool.movies import scan_encodes

    scan_encodes.run_from_args(args)


def cmd_mkvtomp4(args: argparse.Namespace) -> None:
    from tool.movies import mkvtomp4

    for file in args.file:
        mkvtomp4.run(Path(file), apply=args.apply, dest=args.dest)


def cmd_merge_srt(args: argparse.Namespace) -> None:
    from tool.movies import merge_srt

    merge_srt.merge_all(args.directory)


def cmd_library_generate(args: argparse.Namespace) -> None:
    from tool.movies import generate_movie_library

    generate_movie_library.run_generate(args.dir)


def cmd_library_fetch(args: argparse.Namespace) -> None:
    from tool.movies import generate_movie_library

    generate_movie_library.run_fetch(args.query)


def _add_encode_parser(sub: argparse._SubParsersAction[CommandParser]) -> None:
    p = sub.add_parser(
        "encode", example="tool movies encode hq movie.mkv",
        help="legacy preset encoder; use optimize or convert for verified output",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    p.add_argument("preset", choices=PRESETS.keys(), help="encoding preset")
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
    parser.description = "Encode, audit, and remux local video files. MOVIES_DATA_DIR overrides the movie data directory."
    sub = parser.add_subparsers(dest="movies_cmd", required=True, parser_class=CommandParser)

    p_prepare = sub.add_parser(
        "prepare", example="tool movies prepare ~/Downloads/movies",
        help="make Apple-ready MP4s: merge matching .srt files and shrink video where measured quality holds",
        description="Write an Apple-ready MP4 beside each movie, merging matching .srt files and shrinking video where measured "
        "quality holds. Sources are kept. Ctrl-C discards the unfinished movie, keeps finished ones and exits 130; "
        "run the command again to continue.",
    )
    p_prepare.add_argument("paths", nargs="+", type=Path, help="movie files or directories")
    p_prepare.add_argument(
        "--ffmpeg-only", action="store_true",
        help="encode on the CPU with FFmpeg's x265 instead of VideoToolbox: far slower, but smaller for its quality and held to a higher fidelity gate",
    )
    p_prepare.set_defaults(handler=cmd_prepare)

    p_optimize = sub.add_parser(
        "optimize", example="tool movies optimize ~/Movies", help="save space only after measuring output fidelity",
    )
    p_optimize.add_argument("paths", nargs="+", type=Path, help="movie files or directories")
    p_optimize.add_argument("--in-place", action="store_true", help="replace verified MP4 inputs instead of writing siblings")
    p_optimize.set_defaults(handler=cmd_verified)

    p_convert = sub.add_parser(
        "convert", example="tool movies convert movie.mkv", help="make a fidelity-measured hardware-validated Apple-native MP4; grows at most 3×",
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

    p_merge_srt = sub.add_parser("merge-srt", example="tool movies merge-srt movies", help="merge sidecar .srt files into .mp4/.mkv containers")
    p_merge_srt.add_argument("directory", type=Path, help="directory containing .mp4 and .srt pairs")
    p_merge_srt.set_defaults(handler=cmd_merge_srt)

    p_library = sub.add_parser("generate-library", example="tool movies generate-library generate movies", help="generate or fetch static movie-library metadata")
    library_sub = p_library.add_subparsers(dest="library_cmd", required=True, parser_class=CommandParser)
    p_library_generate = library_sub.add_parser("generate", example="tool movies generate-library generate movies", help="generate the HTML movie library page")
    p_library_generate.add_argument("dir", help="movie library directory")
    p_library_generate.set_defaults(handler=cmd_library_generate)
    p_library_fetch = library_sub.add_parser("fetch", example="tool movies generate-library fetch Alien", help="fetch metadata for a specific movie")
    p_library_fetch.add_argument("query", help="movie title to fetch")
    p_library_fetch.set_defaults(handler=cmd_library_fetch)

def build_parser() -> argparse.ArgumentParser:
    """Standalone ``movies`` parser, for direct testing outside the ``tool`` CLI."""
    parser = argparse.ArgumentParser(prog="movies")
    configure_parser(parser)
    return parser
