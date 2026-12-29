#!/usr/bin/env python3
"""
SRT language tags and charset detection shared by subtitle consumers.

The merge-srt command itself lives in the native XSH entry
(src/tool/movies_xsh/merge.xsh); prepare still consumes these helpers.
"""

import subprocess
from pathlib import Path

# Map common filename language tags to ISO 639-2/B codes.
LANG_MAP: dict[str, str] = {
    "en": "eng",
    "eng": "eng",
    "zh": "zho",
    "chi": "zho",
    "zh-hans": "zho",
    "zh-hant": "zho",
    "ja": "jpn",
    "jpn": "jpn",
    "ko": "kor",
    "kor": "kor",
    "fr": "fra",
    "fre": "fra",
    "fra": "fra",
    "de": "deu",
    "ger": "deu",
    "deu": "deu",
    "it": "ita",
    "ita": "ita",
    "es": "spa",
    "spa": "spa",
    "pt": "por",
    "por": "por",
    "ru": "rus",
    "rus": "rus",
    "ar": "ara",
    "ara": "ara",
    "hi": "hin",
    "hin": "hin",
    "th": "tha",
    "tha": "tha",
    "vi": "vie",
    "vie": "vie",
    "tr": "tur",
    "tur": "tur",
    "pl": "pol",
    "pol": "pol",
    "nl": "nld",
    "dut": "nld",
    "nld": "nld",
    "sv": "swe",
    "swe": "swe",
    "da": "dan",
    "dan": "dan",
    "fi": "fin",
    "fin": "fin",
    "no": "nor",
    "nor": "nor",
    "cs": "ces",
    "cze": "ces",
    "ces": "ces",
    "ro": "ron",
    "rum": "ron",
    "ron": "ron",
    "hu": "hun",
    "hun": "hun",
    "el": "ell",
    "gre": "ell",
    "ell": "ell",
    "he": "heb",
    "heb": "heb",
    "id": "ind",
    "ind": "ind",
    "ms": "msa",
    "may": "msa",
    "msa": "msa",
    "uk": "ukr",
    "ukr": "ukr",
    "fa": "fas",
    "per": "fas",
    "fas": "fas",
    "bn": "ben",
    "ben": "ben",
    "ta": "tam",
    "tam": "tam",
    "te": "tel",
    "tel": "tel",
    "ur": "urd",
    "urd": "urd",
    "tl": "tgl",
    "fil": "fil",
    "tgl": "tgl",
}


def detect_srt_encoding(srt_path: Path) -> str | None:
    """Detect the character encoding of an SRT file.

    Returns an ffmpeg-compatible charset name (e.g. 'ISO-8859-1'), or None
    if the file is already valid UTF-8.
    """
    # Quick check: try reading as UTF-8 first.
    try:
        srt_path.read_text(encoding="utf-8")
        return None  # Valid UTF-8, no -sub_charenc needed.
    except UnicodeDecodeError:
        pass

    # Fall back to `file -I` for MIME charset detection.
    try:
        result = subprocess.run(
            ["file", "-bI", str(srt_path)],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except OSError, subprocess.TimeoutExpired:
        return None

    charset = ""
    for part in result.stdout.strip().split(";"):
        part = part.strip()
        if part.lower().startswith("charset="):
            charset = part.split("=", 1)[1].strip()
            break

    if not charset or charset.lower() in ("utf-8", "us-ascii", "binary", "unknown-8bit"):
        return None

    # Map common charset names to ffmpeg-compatible values.
    charset_lower = charset.lower()
    # Some `file` spellings that ffmpeg doesn't recognize directly.
    remap = {
        "iso-8859-1": "ISO-8859-1",
        "iso-8859-2": "ISO-8859-2",
        "iso-8859-5": "ISO-8859-5",
        "iso-8859-7": "ISO-8859-7",
        "iso-8859-9": "ISO-8859-9",
        "iso-8859-15": "ISO-8859-15",
        "windows-1250": "CP1250",
        "windows-1251": "CP1251",
        "windows-1252": "CP1252",
        "windows-1253": "CP1253",
        "windows-1254": "CP1254",
        "windows-1255": "CP1255",
        "windows-1256": "CP1256",
        "windows-1257": "CP1257",
        "windows-1258": "CP1258",
        "koi8-r": "KOI8-R",
        "koi8-u": "KOI8-U",
        "gb2312": "GB2312",
        "gbk": "GBK",
        "gb18030": "GB18030",
        "big5": "BIG5",
        "shift_jis": "SHIFT_JIS",
        "euc-jp": "EUC-JP",
        "euc-kr": "EUC-KR",
    }
    return remap.get(charset_lower, charset.upper())
