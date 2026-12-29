##! Remux MKV to MP4 with stream copy, extracting unsupported streams
##! to sidecar files. Dry run by default; --apply publishes atomically.

use probe
use publish
use scan

## Audio codecs ffmpeg can copy into MP4 without re-encoding.
export pure mp4_audio_codec(codec: Str) -> Bool {
  match codec {
    "aac" => true,
    "mp3" => true,
    "ac3" => true,
    "eac3" => true,
    else => false,
  }
}

## Subtitle codecs convertible losslessly to mov_text.
export pure convertible_sub_codec(codec: Str) -> Bool {
  match codec {
    "subrip" => true,
    "srt" => true,
    "webvtt" => true,
    "mov_text" => true,
    "text" => true,
    "ttml" => true,
    else => false,
  }
}

## Extraction target for one unsupported stream codec.
export type ExtractFormat = {ext: Str, fmt: Str?}

## Returns the sidecar extension and format override for a codec.
export pure ext_format(codec: Str) -> ExtractFormat {
  match codec {
    "dts" => ExtractFormat(ext: ".dts", fmt: "dts"),
    "flac" => ExtractFormat(ext: ".flac", fmt: null),
    "truehd" => ExtractFormat(ext: ".thd", fmt: "truehd"),
    "pcm_s16le" => ExtractFormat(ext: ".wav", fmt: "wav"),
    "pcm_s24le" => ExtractFormat(ext: ".wav", fmt: "wav"),
    "pcm_s32le" => ExtractFormat(ext: ".wav", fmt: "wav"),
    "alac" => ExtractFormat(ext: ".m4a", fmt: "ipod"),
    "opus" => ExtractFormat(ext: ".opus", fmt: null),
    "vorbis" => ExtractFormat(ext: ".ogg", fmt: null),
    "mp2" => ExtractFormat(ext: ".mp2", fmt: "mp2"),
    "wmav1" => ExtractFormat(ext: ".wma", fmt: "asf"),
    "wmav2" => ExtractFormat(ext: ".wma", fmt: "asf"),
    "wmapro" => ExtractFormat(ext: ".wma", fmt: "asf"),
    "ass" => ExtractFormat(ext: ".ass", fmt: "ass"),
    "ssa" => ExtractFormat(ext: ".ass", fmt: "ass"),
    "hdmv_pgs_subtitle" => ExtractFormat(ext: ".sup", fmt: "sup"),
    "pgssub" => ExtractFormat(ext: ".sup", fmt: "sup"),
    "dvd_subtitle" => ExtractFormat(ext: ".sub", fmt: null),
    "vobsub" => ExtractFormat(ext: ".sub", fmt: null),
    "dvbsub" => ExtractFormat(ext: ".sup", fmt: null),
    else => ExtractFormat(ext: f".{codec}", fmt: null),
  }
}

pure container_is_mkv(info: probe.ProbeInfo) -> Bool {
  let fmt = probe.to_str(info.format.raw.get("format_name") ?? null)
  for part in fmt.split(",") {
    let name = part.trim()
    if name == "matroska" or name == "webm" {
      return true
    }
  }
  false
}

## The stream's language tag, trimmed to three characters.
export pure stream_lang(stream_value: probe.ProbeStream) -> Str {
  let raw = probe.to_str(stream_value.tags.get("language") ?? null).trim()
  if raw == "" {
    ""
  } else if raw.byte_len() <= 3 {
    raw
  } else {
    raw[..3]
  }
}

pure is_ascii_alnum(ch: Str) -> Bool {
  (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9")
}

## Makes a value safe to embed in a sidecar filename.
export pure safe_sidecar_part(value: Str) -> Str {
  let trimmed = value.trim()
  var safe = ""
  var i = 0
  while i < trimmed.byte_len() {
    let ch = trimmed[i..i + 1]
    if is_ascii_alnum(ch) {
      safe += ch.lower()
    } else {
      safe += "-"
    }
    i += 1
  }
  var parts: List[Str] = []
  for part in safe.split("-") {
    if part != "" {
      parts += [part]
    }
  }
  let joined = parts.join(separator: "-")
  if joined == "" {
    "und"
  } else {
    joined
  }
}

## Human-readable stream label for reports.
export pure stream_label(stream_value: probe.ProbeStream) -> Str {
  var parts = [f"#{stream_value.index}", stream_value.codec_type, f"({stream_value.codec_name})"]
  let lang = stream_lang(stream_value)
  if lang != "" {
    parts += [f"[{lang}]"]
  }
  parts.join(separator: "  ")
}

## Builds a sidecar filename for one stream.
export pure sidecar_name(stem: Str, stream_value: probe.ProbeStream, ext: Str) -> Str {
  let lang = safe_sidecar_part(stream_lang(stream_value))
  f"{stem}.s{stream_value.index}.{lang}{ext}"
}

## One planned stream disposition.
export type PlanEntry = {label: Str, value: probe.ProbeStream, ext: Str, fmt: Str?}

## The remux plan per disposition.
export type Report = {mp4: List[PlanEntry], extract: List[PlanEntry], block: List[PlanEntry]}

## The plan and its issues: an empty issue list means the remux can proceed.
export type Plan = {report: Report, issues: List[Str]}

## Probes a file and plans its remux dispositions.
export proc plan(path: Path) -> Result[Plan, Str] {
  let info = match probe.ffprobe(path) {
    Ok(value) => value,
    Err(e) => {
      return Err(e)
    },
  }
  Ok(classify(info))
}

## Classifies probed streams into remux dispositions with issues.
export pure classify(info: probe.ProbeInfo) -> Plan {
  if !container_is_mkv(info) {
    return Plan(report: Report(mp4: [], extract: [], block: []), issues: ["not an MKV / WebM container"])
  }
  var mp4_entries: List[PlanEntry] = []
  var extract_entries: List[PlanEntry] = []
  var block_entries: List[PlanEntry] = []
  var issues: List[Str] = []
  for stream_value in info.streams {
    let codec = stream_value.codec_name.lower()
    let label = stream_label(stream_value)
    if stream_value.codec_type == "video" {
      if probe.is_image_video_stream(stream_value) {
        continue
      }
      if probe.avfoundation_decodable(codec) {
        mp4_entries += [PlanEntry(label: label, value: stream_value, ext: "", fmt: null)]
      } else {
        block_entries += [PlanEntry(label: label, value: stream_value, ext: "", fmt: null)]
        issues += [f"video codec AVFoundation cannot decode: {stream_value.codec_name}"]
      }
    } else if stream_value.codec_type == "audio" {
      if mp4_audio_codec(codec) {
        mp4_entries += [PlanEntry(label: label, value: stream_value, ext: "", fmt: null)]
      } else {
        let target = ext_format(codec)
        extract_entries += [PlanEntry(label: label, value: stream_value, ext: target.ext, fmt: target.fmt)]
      }
    } else if stream_value.codec_type == "subtitle" {
      if convertible_sub_codec(codec) {
        mp4_entries += [PlanEntry(label: label, value: stream_value, ext: "", fmt: null)]
      } else {
        let target = ext_format(codec)
        extract_entries += [PlanEntry(label: label, value: stream_value, ext: target.ext, fmt: target.fmt)]
      }
    }
  }
  if probe.video_streams(info).is_empty() {
    issues += ["no video stream"]
  }
  Plan(report: Report(mp4: mp4_entries, extract: extract_entries, block: block_entries), issues: issues)
}

pure c_rst() -> Str {
  scan.esc() + "[0m"
}

pure c_dim() -> Str {
  scan.esc() + "[2m"
}

pure c_bold() -> Str {
  scan.esc() + "[1m"
}

pure c_bgreen() -> Str {
  scan.esc() + "[92m"
}

pure c_byellow() -> Str {
  scan.esc() + "[93m"
}

pure c_bred() -> Str {
  scan.esc() + "[91m"
}

proc print_report(report: Report, stem: Str, prefix: Str) {
  for entry in report.mp4 {
    print f"  {c_bgreen()}→ mp4{c_rst()}  {entry.label}"
  }
  for entry in report.extract {
    let sidecar = sidecar_name(stem, entry.value, entry.ext)
    print f"  {c_byellow()}→ extract{c_rst()}  {entry.label}  {c_dim()}→{c_rst()}  {c_byellow()}{prefix}{sidecar}{c_rst()}"
  }
  for entry in report.block {
    print f"  {c_bred()}✗ block{c_rst()}  {entry.label}"
  }
  if report.mp4.is_empty() and report.extract.is_empty() and report.block.is_empty() {
    print f"  {c_dim()}(no streams){c_rst()}"
  }
  print ""
  if report.block.is_empty() {
    var parts: List[Str] = [f"{report.mp4.len()} stream(s) → mp4"]
    if !report.extract.is_empty() {
      parts += [f"{report.extract.len()} stream(s) → sidecar"]
    }
    if report.mp4.is_empty() {
      parts += [f"{c_dim()}(no video in mp4){c_rst()}"]
    }
    print f"  {c_bgreen()}eligible{c_rst()} — {parts.join(separator: ", ")}"
  }
}

proc run_ffmpeg(argv: List[Str], label: Str) -> Result[Unit, Str] {
  let limit = time.seconds(600)
  var captured_stderr = ""
  var captured_code = 1
  var failure = ""
  match try run.capture --text --timeout=limit @argv {
    Ok(captured) => {
      captured_stderr = captured.stderr
      captured_code = captured.status.exit_code() ?? 1
    }
    Err(e) => {
      failure = e.message
    }
  }
  if failure != "" {
    return Err(failure)
  }
  if captured_code != 0 {
    let detail = captured_stderr.trim()
    if detail == "" {
      return Err(f"{label} failed")
    }
    return Err(detail)
  }
  Ok(())
}

pure file_stem(path: Path) -> Str {
  let name = path.name
  var dot = -1
  var i = 0
  while i < name.byte_len() {
    if name[i..i + 1] == "." {
      dot = i
    }
    i += 1
  }
  if dot <= 0 {
    name
  } else {
    name[..dot]
  }
}

proc do_remux(src: Path, mp4_entries: List[PlanEntry], dest: Path) -> Result[Path, Str] {
  let out = dest / f"{file_stem(src)}.mp4"
  if publish.lexists(out) {
    return Err(f"output already exists: {out.display()}")
  }
  var argv = ["ffmpeg", "-nostdin", "-hide_banner", "-y", "-loglevel", "error", "-i", src.display()]
  var has_subs = false
  for entry in mp4_entries {
    argv += ["-map", f"0:{entry.value.index}"]
    if entry.value.codec_type == "subtitle" {
      has_subs = true
    }
  }
  argv += ["-c", "copy"]
  if has_subs {
    argv += ["-c:s", "mov_text"]
  }
  argv += ["-movflags", "+faststart", "-map_metadata", "0", "-map_chapters", "0", out.display()]
  match run_ffmpeg(argv, "remux") {
    Err(e) => Err(e),
    Ok(_) => {
      match fs.stat(out) {
        Err(_) => {
          let _ = out.remove()
          Err("ffmpeg produced empty output")
        }
        Ok(st) => {
          if st.size == 0 {
            let _ = out.remove()
            Err("ffmpeg produced empty output")
          } else {
            Ok(out)
          }
        }
      }
    }
  }
}

proc do_extractions(src: Path, extract_entries: List[PlanEntry], dest: Path) -> Result[List[Path], Str] {
  let stem = file_stem(src)
  var outputs: List[Path] = []
  for entry in extract_entries {
    let out = dest / sidecar_name(stem, entry.value, entry.ext)
    if publish.lexists(out) {
      return Err(f"sidecar already exists: {out.display()}")
    }
    var argv = ["ffmpeg", "-nostdin", "-hide_banner", "-y", "-loglevel", "error", "-i", src.display(), "-map", f"0:{entry.value.index}", "-c", "copy"]
    let fmt = entry.fmt
    if fmt != null and fmt != "" {
      argv += ["-f", fmt]
    }
    argv += [out.display()]
    match run_ffmpeg(argv, f"extract stream {entry.value.index}") {
      Err(e) => {
      return Err(e)
    },
      Ok(_) => {}
    }
    match fs.stat(out) {
      Err(_) => {
        let _ = out.remove()
        return Err(f"ffmpeg produced empty sidecar for stream {entry.value.index}")
      }
      Ok(st) => {
        if st.size == 0 {
          let _ = out.remove()
          return Err(f"ffmpeg produced empty sidecar for stream {entry.value.index}")
        }
      }
    }
    outputs += [out]
  }
  Ok(outputs)
}

## Formats a byte count for display.
export pure fmt_size(n: Int) -> Str {
  if n >= 1000000000 {
    f"{(n.float() / 1000000000.0).format(precision: 2)} GB"
  } else if n >= 1000000 {
    f"{(n.float() / 1000000.0).format(precision: 1)} MB"
  } else {
    f"{(n.float() / 1000.0).format(precision: 0)} KB"
  }
}

pure same_parent(a: Path, b: Path) -> Bool {
  a.display() == b.display()
}

proc absolutize(path: Path) -> Result[Path, Str] {
  if path.display().starts_with("/") {
    Ok(path.normalize())
  } else {
    match fs.cwd() {
      Ok(cwd) => Ok((cwd / path).normalize()),
      Err(e) => Err(e.message),
    }
  }
}

## Checks eligibility and optionally remuxes one file; returns the exit code.
export proc remux(input_path: Path, apply: Bool, dest: Str?) -> Result[Int, Str] {
  let path = match absolutize(input_path) {
    Ok(value) => value,
    Err(e) => {
      return Err(f"Error: {e}")
    },
  }
  if !(path.is_file() ?? false) {
    return Err(f"Error: not a file: {path.display()}")
  }
  var dest_dir = path.parent
  if dest != null and dest != "" {
    match absolutize(Path(dest)) {
      Ok(value) => {
        dest_dir = value
      }
      Err(e) => {
        return Err(f"Error: {e}")
      },
    }
  }
  let planned = match plan(path) {
    Ok(value) => value,
    Err(e) => {
      return Err(f"Error: {e}")
    },
  }
  let report = planned.report
  let issues = planned.issues
  let empty_report = report.mp4.is_empty() and report.extract.is_empty() and report.block.is_empty()
  if empty_report and !issues.is_empty() {
    print f"{path.name}: {issues[0]}"
    return Ok(1)
  }
  print ""
  print f"{c_bold()}{path.name}{c_rst()}"
  let stem = file_stem(path)
  var prefix = ""
  if !same_parent(dest_dir, path.parent) {
    prefix = f"{dest_dir.display()}/"
  }
  print_report(report, stem, prefix)
  if !issues.is_empty() {
    return Ok(1)
  }
  if !apply {
    print ""
    print f"{c_dim()}Dry run — pass --apply to remux{c_rst()}"
    return Ok(0)
  }
  match dest_dir.mkdir(parents: true) {
    Err(e) => {
      return Err(f"Error: {e.message}")
    },
    Ok(_) => {}
  }
  let mp4_name = f"{stem}.mp4"
  print ""
  print f"Remuxing to {(dest_dir / mp4_name).display()} …"
  let out = dest_dir / mp4_name
  var sidecar_paths: List[Path] = []
  for entry in report.extract {
    sidecar_paths += [dest_dir / sidecar_name(stem, entry.value, entry.ext)]
  }
  if publish.lexists(out) {
    return Err(f"Error: output already exists: {out.display()}")
  }
  for sidecar in sidecar_paths {
    if publish.lexists(sidecar) {
      return Err(f"Error: sidecar already exists: {sidecar.display()}")
    }
  }
  let stage_result = fs.temp_sibling(dest_dir / "stage")
  let stage_dir = match stage_result {
    Ok(value) => value,
    Err(e) => {
      return Err(f"Error: {e.message}")
    },
  }
  match stage_dir.mkdir(parents: false) {
    Err(e) => {
      return Err(f"Error: {e.message}")
    },
    Ok(_) => {}
  }
  defer {
    let _ = stage_dir.remove_dir()
  }
  let staged_remux = match do_remux(path, report.mp4, stage_dir) {
    Ok(value) => value,
    Err(e) => {
      return Err(f"Error: {e}")
    },
  }
  var staged_sidecars: List[Path] = []
  if !report.extract.is_empty() {
    match do_extractions(path, report.extract, stage_dir) {
      Ok(value) => {
        staged_sidecars = value
      }
      Err(e) => {
        return Err(f"Error: {e}")
      },
    }
  }
  var pairs: List[publish.PublishPair] = [publish.PublishPair(staged: staged_remux, output: out)]
  var si = 0
  while si < staged_sidecars.len() {
    pairs += [publish.PublishPair(staged: staged_sidecars[si], output: sidecar_paths[si])]
    si += 1
  }
  match publish.publish_outputs(pairs) {
    Err(message) => {
      return Err(f"Error: {message}")
    },
    Ok(_) => {}
  }
  let in_size = match fs.stat(path) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(f"Error: {e.message}")
    },
  }
  let out_size = match fs.stat(out) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(f"Error: {e.message}")
    },
  }
  let delta = out_size - in_size
  var sign = ""
  if delta >= 0 {
    sign = "+"
  }
  var rel = out.name
  if !same_parent(dest_dir, path.parent) {
    rel = out.display()
  }
  print f"  done  {c_dim()}{path.name}{c_rst()}  →  {c_bold()}{rel}{c_rst()}  ({fmt_size(out_size)}, {sign}{fmt_size(delta)})"
  if !report.extract.is_empty() {
    print ""
    print f"Extracted {report.extract.len()} sidecar stream(s):"
    for sidecar in sidecar_paths {
      var srel = sidecar.name
      if !same_parent(dest_dir, path.parent) {
        srel = sidecar.display()
      }
      let sz = match fs.stat(sidecar) {
        Ok(st) => fmt_size(st.size),
        Err(_) => fmt_size(0),
      }
      print f"  {c_dim()}→{c_rst()}  {c_byellow()}{srel}{c_rst()}  ({sz})"
    }
  }
  print ""
  Ok(0)
}
