import argparse

from tool.help import CommandParser
from tool.music import album as album_cmd
from tool.music import art as art_cmd
from tool.music import audit, scan, suggest, tag, transcode
from tool.music import autotag as autotag_cmd
from tool.music import resolve as resolve_cmd


def configure_parser(parser: argparse.ArgumentParser) -> None:
    parser.description = "Audit, tag, transcode, and find recommendations for a local audio library. ACOUSTID_API_KEY supplies the AcoustID key for fingerprinting."
    sub = parser.add_subparsers(dest="music_cmd", required=True, parser_class=CommandParser)

    p_scan = sub.add_parser(
        "scan", example="tool music scan .", help="report codec, bitrate, tags, lossy-transcode suspicion, and mastering flags for audio files"
    )
    scan.configure_parser(p_scan)
    p_scan.set_defaults(handler=scan.run)

    p_audit = sub.add_parser("audit", example="tool music audit music", help="report tag completeness across a music library")
    audit.configure_parser(p_audit)
    p_audit.set_defaults(handler=audit.run)

    p_art = sub.add_parser("art", example="tool music art --dry-run music", help="fetch album artwork and embed it or save a sidecar")
    art_cmd.configure_parser(p_art)
    p_art.set_defaults(handler=art_cmd.run)

    p_tag = sub.add_parser("tag", example="tool music tag --read song.flac", help="fingerprint a file and write MusicBrainz/AcoustID metadata")
    tag.configure_parser(p_tag)
    p_tag.set_defaults(handler=tag.run)

    p_autotag = sub.add_parser("autotag", example="tool music autotag --dry-run music", help="burn down a directory's tagging queue with unambiguous matches")
    autotag_cmd.configure_parser(p_autotag)
    p_autotag.set_defaults(handler=autotag_cmd.run)

    p_resolve = sub.add_parser("resolve", example="tool music resolve --dry-run music", help="choose a release for files that already have a recording MBID")
    resolve_cmd.configure_parser(p_resolve)
    p_resolve.set_defaults(handler=resolve_cmd.run)

    p_match = sub.add_parser("match-album", example="tool music match-album --dry-run album", help="match a folder to one release by album, artist, and track count")
    album_cmd.configure_parser(p_match)
    p_match.set_defaults(handler=album_cmd.run)

    p_suggest = sub.add_parser("suggest", example="tool music suggest playlist", help="suggest artists to add to a playlist (ListenBrainz similar artists)")
    suggest.configure_parser(p_suggest)
    p_suggest.set_defaults(handler=suggest.run)

    p_transcode = sub.add_parser("transcode", example="tool music transcode music", help="convert audio to a taggable container, remuxing losslessly when possible")
    transcode.configure_parser(p_transcode)
    p_transcode.set_defaults(handler=transcode.run)


def build_parser() -> argparse.ArgumentParser:
    """Standalone ``music`` parser, for direct testing outside the ``tool`` CLI."""
    parser = argparse.ArgumentParser(prog="music")
    configure_parser(parser)
    return parser
