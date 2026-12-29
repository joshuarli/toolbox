##! Merge sidecar .srt files into media containers as subtitle streams.

use probe
use publish

## Maps a filename language tag to its ISO 639-2/B code, if recognized.
export pure lang_code(candidate: Str) -> Str? {
  match candidate {
    "en" => "eng",
    "eng" => "eng",
    "zh" => "zho",
    "chi" => "zho",
    "zh-hans" => "zho",
    "zh-hant" => "zho",
    "ja" => "jpn",
    "jpn" => "jpn",
    "ko" => "kor",
    "kor" => "kor",
    "fr" => "fra",
    "fre" => "fra",
    "fra" => "fra",
    "de" => "deu",
    "ger" => "deu",
    "deu" => "deu",
    "it" => "ita",
    "ita" => "ita",
    "es" => "spa",
    "spa" => "spa",
    "pt" => "por",
    "por" => "por",
    "ru" => "rus",
    "rus" => "rus",
    "ar" => "ara",
    "ara" => "ara",
    "hi" => "hin",
    "hin" => "hin",
    "th" => "tha",
    "tha" => "tha",
    "vi" => "vie",
    "vie" => "vie",
    "tr" => "tur",
    "tur" => "tur",
    "pl" => "pol",
    "pol" => "pol",
    "nl" => "nld",
    "dut" => "nld",
    "nld" => "nld",
    "sv" => "swe",
    "swe" => "swe",
    "da" => "dan",
    "dan" => "dan",
    "fi" => "fin",
    "fin" => "fin",
    "no" => "nor",
    "nor" => "nor",
    "cs" => "ces",
    "cze" => "ces",
    "ces" => "ces",
    "ro" => "ron",
    "rum" => "ron",
    "ron" => "ron",
    "hu" => "hun",
    "hun" => "hun",
    "el" => "ell",
    "gre" => "ell",
    "ell" => "ell",
    "he" => "heb",
    "heb" => "heb",
    "id" => "ind",
    "ind" => "ind",
    "ms" => "msa",
    "may" => "msa",
    "msa" => "msa",
    "uk" => "ukr",
    "ukr" => "ukr",
    "fa" => "fas",
    "per" => "fas",
    "fas" => "fas",
    "bn" => "ben",
    "ben" => "ben",
    "ta" => "tam",
    "tam" => "tam",
    "te" => "tel",
    "tel" => "tel",
    "ur" => "urd",
    "urd" => "urd",
    "tl" => "tgl",
    "fil" => "fil",
    "tgl" => "tgl",
    else => null,
  }
}

pure last_dot(text: Str) -> Int {
  var found = -1
  var i = 0
  while i < text.byte_len() {
    if text[i..i + 1] == "." {
      found = i
    }
    i += 1
  }
  found
}

## Extracts a language code from an SRT filename's last dotted segment.
export pure detect_language(srt_path: Path) -> Str? {
  let name = srt_path.name
  if !name.ends_with(".srt") {
    return null
  }
  let stem = name[..name.byte_len() - 4]
  let dot = last_dot(stem)
  if dot < 0 or dot == stem.byte_len() - 1 {
    return null
  }
  lang_code(stem[dot + 1..].lower())
}

## Maps a detected charset name to the spelling ffmpeg accepts.
export pure charset_remap(charset: Str) -> Str {
  let lowered = charset.lower()
  match lowered {
    "iso-8859-1" => "ISO-8859-1",
    "iso-8859-2" => "ISO-8859-2",
    "iso-8859-5" => "ISO-8859-5",
    "iso-8859-7" => "ISO-8859-7",
    "iso-8859-9" => "ISO-8859-9",
    "iso-8859-15" => "ISO-8859-15",
    "windows-1250" => "CP1250",
    "windows-1251" => "CP1251",
    "windows-1252" => "CP1252",
    "windows-1253" => "CP1253",
    "windows-1254" => "CP1254",
    "windows-1255" => "CP1255",
    "windows-1256" => "CP1256",
    "windows-1257" => "CP1257",
    "windows-1258" => "CP1258",
    "koi8-r" => "KOI8-R",
    "koi8-u" => "KOI8-U",
    "gb2312" => "GB2312",
    "gbk" => "GBK",
    "gb18030" => "GB18030",
    "big5" => "BIG5",
    "shift_jis" => "SHIFT_JIS",
    "euc-jp" => "EUC-JP",
    "euc-kr" => "EUC-KR",
    else => charset.upper(),
  }
}

pure charset_from_file_output(output: Str) -> Str? {
  for part in output.trim().split(";") {
    let trimmed = part.trim()
    if trimmed.lower().starts_with("charset=") {
      let value = trimmed.split("=")[1].trim()
      if value == "" {
        return null
      }
      let lowered = value.lower()
      let mapped: Str? = match lowered {
        "utf-8" => null,
        "us-ascii" => null,
        "binary" => null,
        "unknown-8bit" => null,
        else => charset_remap(value),
      }
      return mapped
    }
  }
  null
}

## Detects an SRT file's charset, or null when it is already valid UTF-8.
export proc detect_srt_encoding(srt_path: Path) -> Result[Str?, Error] {
  let raw = srt_path.read_bytes()?
  match raw.utf8() {
    Ok(_) => Ok(null),
    Err(_) => {
      let argv = ["file", "-bI", srt_path.display()]
      var captured_stdout = ""
      var captured_code = 1
      let limit = time.seconds(10)
      match try run.capture --text --timeout=limit @argv {
        Ok(captured) => {
          captured_stdout = captured.stdout
          captured_code = captured.status.exit_code() ?? 1
        }
        Err(_) => {}
      }
      if captured_code != 0 {
        Ok(null)
      } else {
        Ok(charset_from_file_output(captured_stdout))
      }
    }
  }
}

## One video file and a sidecar SRT targeting it.
export type SrtPair = {video: Path, srt: Path}

pure srt_stem(name: Str) -> Str {
  name[..name.byte_len() - 4]
}

## Finds (video, srt) pairs in a directory; multiple SRTs may target one video.
export proc find_srt_pairs(directory: Path) -> Result[List[SrtPair], Error] {
  var srts: List[Path] = []
  for entry in fs.children(directory)? {
    if entry.kind == "file" and entry.name.ends_with(".srt") {
      srts += [entry.path]
    }
  }
  var sorted_srts: List[Path] = []
  for srt in srts {
    var inserted = false
    var next: List[Path] = []
    for existing in sorted_srts {
      if !inserted and srt.name < existing.name {
        next += [srt]
        inserted = true
      }
      next += [existing]
    }
    if !inserted {
      next += [srt]
    }
    sorted_srts = next
  }
  var pairs: List[SrtPair] = []
  for srt in sorted_srts {
    var stem = srt_stem(srt.name)
    var candidates = [stem]
    while "." in stem {
      stem = stem[..last_dot(stem)]
      candidates += [stem]
    }
    var matched = false
    for cand in candidates {
      if matched {
        break
      }
      for ext in [".mp4", ".mkv"] {
        let video = directory / f"{cand}{ext}"
        if video.is_file() ?? false {
          pairs += [SrtPair(video: video, srt: srt)]
          matched = true
          break
        }
      }
    }
  }
  Ok(pairs)
}

## The codec name that makes a video unplayable by AVFoundation, if any.
export pure avfoundation_refusal(info: probe.ProbeInfo) -> Str? {
  let video = probe.first_video(info)
  if video == null {
    "no video track"
  } else if probe.avfoundation_decodable(video.codec_name) {
    null
  } else {
    video.codec_name
  }
}

pure is_blank_bytes(raw: Bytes) -> Bool {
  var blank = true
  for byte in raw {
    match byte {
      9 => {},
      10 => {},
      11 => {},
      12 => {},
      13 => {},
      32 => {},
      else => {
        blank = false
      },
    }
  }
  blank
}

pure null_ratio(raw: Bytes) -> Float {
  if raw.len() == 0 {
    return 0.0
  }
  var zeros = 0
  for byte in raw {
    if byte == 0 {
      zeros += 1
    }
  }
  zeros.float() / raw.len().float()
}

pure lower_suffix(path: Path) -> Str {
  let name = path.name
  let dot = last_dot(name)
  if dot < 0 {
    ""
  } else {
    name[dot..].lower()
  }
}

## Merges one SRT into one video as an additional subtitle stream.
export proc merge_one(video_path: Path, srt_path: Path, sub_charenc: Str?) -> Bool {
  let info_result = probe.ffprobe(video_path)
  let info = match info_result {
    Ok(value) => value,
    Err(e) => {
      eprint f"  Could not probe video file: {e}"
      return false
    }
  }
  let refusal = avfoundation_refusal(info)
  if refusal != null {
    eprint f"  Refusing {video_path.name}: {refusal} cannot be played by AVFoundation"
    return false
  }
  let raw_result = srt_path.read_bytes()
  let raw = match raw_result {
    Ok(value) => value,
    Err(e) => {
      eprint f"  Could not read SRT file: {e.message}"
      return false
    }
  }
  if is_blank_bytes(raw) {
    eprint "  SRT file is empty — skipping"
    return false
  }
  let ratio = null_ratio(raw)
  if ratio > 0.9 {
    eprint f"  SRT file appears corrupted ({(ratio * 100.0).format(precision: 0)}% null bytes) — skipping"
    return false
  }
  let lang = detect_language(srt_path)
  let identity_result = publish.source_identity(video_path)
  let video_identity = match identity_result {
    Ok(value) => value,
    Err(e) => {
      eprint f"  Could not stat video file: {e.message}"
      return false
    }
  }
  var n_subs = 0
  if lang != null {
    n_subs = probe.subtitle_streams(info).len()
  }
  let suffix = lower_suffix(video_path)
  let is_mp4 = suffix == ".mp4"
  var sub_args: List[Str] = []
  var mux_args: List[Str] = []
  if is_mp4 {
    sub_args = ["-c:s", "mov_text"]
    mux_args = ["-movflags", "+faststart"]
  }
  let tmp_result = fs.temp_sibling(video_path)
  let tmp_named = match tmp_result {
    Ok(value) => value,
    Err(e) => {
      eprint f"  Error: ffmpeg failed: {e.message}"
      return false
    }
  }
  let tmp = Path(f"{tmp_named.display()}{suffix}")
  defer {
    let _ = tmp.remove()
  }
  var argv = ["ffmpeg", "-nostdin", "-hide_banner", "-y", "-loglevel", "error", "-i", video_path.display()]
  if sub_charenc != null and sub_charenc != "" {
    argv += ["-sub_charenc", sub_charenc]
  }
  argv += ["-i", srt_path.display(), "-map", "0", "-map", "1", "-c", "copy"]
  argv += sub_args
  if lang != null and lang != "" {
    argv += [f"-metadata:s:s:{n_subs}", f"language={lang}"]
  }
  argv += mux_args
  argv += ["-map_metadata", "0", "-map_chapters", "0", tmp.display()]
  let limit = time.seconds(600)
  var captured_stderr = ""
  var captured_code = 1
  var capture_failed = ""
  match try run.capture --text --timeout=limit @argv {
    Ok(captured) => {
      captured_stderr = captured.stderr
      captured_code = captured.status.exit_code() ?? 1
    }
    Err(e) => {
      capture_failed = e.message
    }
  }
  if capture_failed != "" {
    eprint f"  Error: ffmpeg failed: {capture_failed}"
    return false
  }
  if captured_code != 0 {
    if captured_stderr.trim() != "" {
      eprint f"  ffmpeg: {captured_stderr.trim()}"
    }
    return false
  }
  match fs.stat(tmp) {
    Err(_) => {
      eprint "  Error: ffmpeg produced empty output"
      return false
    }
    Ok(st) => {
      if st.size == 0 {
        eprint "  Error: ffmpeg produced empty output"
        return false
      }
    }
  }
  match publish.atomic_replace(tmp, video_path, video_identity) {
    Ok(_) => true,
    Err(message) => {
      eprint f"  Error: could not replace {video_path.name}: {message}"
      false
    }
  }
}

## Moves a file to the Trash using the trash CLI.
export proc trash_file(path: Path) -> Bool {
  let argv = ["trash", path.display()]
  let limit = time.seconds(30)
  var detail = ""
  var ok = false
  match try run.capture --text --timeout=limit @argv {
    Ok(captured) => {
      let code = captured.status.exit_code() ?? 1
      if code == 0 {
        ok = true
      } else {
        detail = captured.stderr.trim()
        if detail == "" {
          detail = f"exit {code}"
        }
      }
    }
    Err(e) => {
      detail = e.message
    }
  }
  if !ok {
    eprint f"  Warning: could not trash {path.name}: {detail}"
  }
  ok
}

## Finds and merges all SRT/video pairs in a directory; returns the exit code.
export proc merge_all(directory: Path) -> Result[Int, Str] {
  if !(directory.is_dir() ?? false) {
    return Err(f"Error: not a directory: {directory.display()}")
  }
  let pairs_result = find_srt_pairs(directory)
  let pairs = match pairs_result {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    },
  }
  if pairs.is_empty() {
    print "No .srt files found alongside .mp4 or .mkv files."
    return Ok(0)
  }
  let noun = if pairs.len() == 1 {
    "file"
  } else {
    "files"
  }
  print f"Found {pairs.len()} SRT {noun} to merge."
  print ""
  var merged = 0
  var failed = 0
  for pair in pairs {
    print f"  {pair.video.name}  ←  {pair.srt.name}"
    let charenc_result = detect_srt_encoding(pair.srt)
    var sub_charenc: Str? = null
    match charenc_result {
      Ok(value) => {
        sub_charenc = value
      }
      Err(_) => {}
    }
    var srt_identity: publish.SourceIdentity? = null
    match publish.source_identity(pair.srt) {
      Ok(value) => {
        srt_identity = value
      }
      Err(_) => {}
    }
    if merge_one(pair.video, pair.srt, sub_charenc) {
      var unchanged = false
      if srt_identity != null {
        match publish.source_identity(pair.srt) {
          Ok(current) => {
            unchanged = current == srt_identity
          }
          Err(_) => {}
        }
      }
      if unchanged and trash_file(pair.srt) {
        var note = ""
        if sub_charenc != null and sub_charenc != "" {
          note = f" (decoded as {sub_charenc})"
        }
        print f"    ✓ merged, SRT trashed{note}"
      } else {
        print "    ✓ merged (SRT kept — changed or trash failed)"
      }
      merged += 1
    } else {
      print "    ✗ failed"
      failed += 1
    }
  }
  print ""
  print f"{merged} merged, {failed} failed"
  if failed > 0 {
    Ok(1)
  } else {
    Ok(0)
  }
}
