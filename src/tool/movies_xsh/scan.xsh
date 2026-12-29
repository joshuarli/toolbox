##! Scan movie files for encode quality issues: ANSI rendering,
##! file collection, severity ordering, and the scan driver.

use probe

## The ANSI escape character.
export pure esc() -> Str {
  match bytes.from_ints([27]) {
    Ok(b) => b.utf8() ?? "",
    Err(_) => "",
  }
}

## ANSI style code for rst.
export pure rst() -> Str {
  esc() + "[0m"
}

## ANSI style code for bold.
export pure bold() -> Str {
  esc() + "[1m"
}

## ANSI style code for dim.
export pure dim() -> Str {
  esc() + "[2m"
}

## ANSI style code for red.
export pure red() -> Str {
  esc() + "[1;31m"
}

## ANSI style code for yellow.
export pure yellow() -> Str {
  esc() + "[1;33m"
}

## ANSI style code for green.
export pure green() -> Str {
  esc() + "[1;32m"
}

## ANSI style code for bgreen.
export pure bgreen() -> Str {
  esc() + "[92m"
}

## ANSI style code for cyan.
export pure cyan() -> Str {
  esc() + "[1;36m"
}

## ANSI style code for magenta.
export pure magenta() -> Str {
  esc() + "[1;35m"
}

## ANSI style code for orange.
export pure orange() -> Str {
  esc() + "[1;38;5;208m"
}

## ANSI style code for purple.
export pure purple() -> Str {
  esc() + "[38;5;135m"
}

## Resolution label with tier color.
export pure color_res(width: Int, height: Int) -> Str {
  let text = f"{width}×{height}"
  var color = red()
  if width >= 6000 {
    color = orange()
  } else if height >= 2160 {
    color = purple()
  } else if height >= 1440 {
    color = bgreen()
  } else if height >= 1080 {
    color = green()
  } else if height >= 720 {
    color = yellow()
  }
  f"{color}{text}{rst()}"
}

## Video codec display with tier color.
export pure color_vcodec(display: Str, tier: Str, codec_name: Str) -> Str {
  var color = dim()
  if codec_name == "av1" {
    color = bgreen()
  } else if tier == "A" {
    color = green()
  } else if tier == "B" {
    color = yellow()
  } else if tier == "C" {
    color = red()
  }
  f"{color}{display}{rst()}"
}

## Audio codec display with tier color.
export pure color_acodec(display: Str, tier: Str) -> Str {
  var color = dim()
  if tier == "L" {
    color = purple()
  } else if tier == "A" {
    color = green()
  } else if tier == "B" {
    color = yellow()
  } else if tier == "C" {
    color = red()
  }
  f"{color}{display}{rst()}"
}

pure trim_fixed(text: Str) -> Str {
  var out = text
  if "." in out {
    while out.ends_with("0") and out.byte_len() > 1 {
      out = out[..out.byte_len() - 1]
    }
    if out.ends_with(".") {
      out += "0"
    }
  }
  out
}

## Colored BPP label with resolution-normalized zones.
export pure color_bpp(bpp: Float, tier: Str, width: Int, height: Int) -> Str {
  let text = f"BPP {bpp.format(precision: 4)}"
  if bpp == 0.0 {
    return f"{dim()}{text}{rst()}"
  }
  let range = probe.bpp_range(tier)
  if range == null {
    return text
  }
  let bounds = range
  let normalized = probe.norm_bpp(bpp, width, height)
  var color = green()
  if normalized < bounds.red_low or normalized > bounds.red_high or bpp > bounds.red_high {
    color = red()
  } else if normalized < bounds.yellow_low or normalized > bounds.yellow_high or bpp > bounds.yellow_high {
    color = yellow()
  }
  f"{color}{text}{rst()}"
}

## Colored quality score label.
export pure color_quality_score(score: Int) -> Str {
  let text = f"Q:{score}"
  var color = dim()
  if score >= 80 {
    color = green()
  } else if score >= 72 {
    color = yellow()
  } else if score != 0 {
    color = red()
  }
  f"{color}{text}{rst()}"
}

## Audio bitrate-per-channel label, or null when not applicable.
export pure color_audio_bpc(br_kbps: Int?, channels: Int, tier: Str) -> Str? {
  let kbps = br_kbps
  if kbps == null or kbps == 0 or channels == 0 or tier == "L" {
    return null
  }
  let bpc = kbps / channels
  var color = cyan()
  if bpc < 16 {
    color = red()
  } else if bpc < 32 {
    color = yellow()
  } else if bpc < 96 {
    color = green()
  }
  f"{color}{bpc}/ch{rst()}"
}

pure flag_style(key: Str) -> List[Str] {
  match key {
    "old_codec" => [red(), "OLD_CODEC"],
    "old_audio" => [red(), "OLD_AUDIO"],
    "bloated" => [red(), "BLOATED"],
    "thin" => [yellow(), "THIN"],
    "interlaced" => [magenta(), "INTERLACED"],
    "not_h265" => [yellow(), "NOT_H265"],
    "low_audio_br" => [yellow(), "LOW_AUDIO_BR"],
    "mp3_audio" => [cyan(), "MP3_AUDIO"],
    else => [cyan(), key.upper()],
  }
}

## Renders one flag with its style and detail.
export pure render_flag(flag: Str) -> Str {
  let key = flag.split(":")[0]
  let styled = flag_style(key)
  let detail = flag[key.byte_len()..]
  f"{styled[0]}{bold()}[{styled[1]}{detail.upper()}]{rst()}"
}

## Renders one audio stream line.
export pure render_audio_line(info: probe.AudioInfo) -> Str {
  var parts: List[Str] = [color_acodec(info.codec, info.tier)]
  if info.ch != "" {
    parts += [info.ch]
  }
  if info.tier == "L" {
    parts += [f"{purple()}lossless{rst()}"]
  }
  let kbps = info.br_kbps
  if kbps != null and kbps != 0 {
    parts += [f"{kbps} kbps"]
  }
  let bpc = color_audio_bpc(info.br_kbps, info.channels, info.tier)
  if bpc != null {
    parts += [bpc]
  }
  if info.lang != "" {
    parts += [f"{dim()}({info.lang}){rst()}"]
  }
  parts.join(separator: "  ")
}

## One scanned file with its display name.
export type ScanResult = {name: Str, analysis: probe.Analysis}

## Prints one scan result block.
export proc print_result(result: ScanResult) {
  let analysis = result.analysis
  let error = analysis.error
  if error != null {
    print f"{bold()}{result.name}{rst()}"
    print f"  {red()}Error: {error}{rst()}"
    print ""
    return
  }
  let video = analysis.video
  if video == null {
    print f"{bold()}{result.name}{rst()}"
    print f"  {red()}Error: no video stream{rst()}"
    print ""
    return
  }
  print f"{bold()}{result.name}{rst()}  {dim()}{analysis.duration_min.format(precision: 1)} min · {trim_fixed(analysis.size_gb.format(precision: 2))} GB{rst()}"
  var v_parts: List[Str] = [color_vcodec(video.codec, video.tier, video.codec_name)]
  if video.bit_depth != 0 {
    v_parts += [f"{video.bit_depth}-bit"]
  }
  v_parts += [color_res(video.width, video.height), f"{video.fps} fps"]
  if video.br_mbps != 0.0 {
    v_parts += [f"{trim_fixed(video.br_mbps.format(precision: 2))} Mbps"]
  }
  if video.bpp != 0.0 {
    v_parts += [color_bpp(video.bpp, video.tier, video.width, video.height)]
  }
  let scored = probe.quality_score(video, analysis.video_flags)
  v_parts += [color_quality_score(scored.score)]
  print f"  {dim()}Video{rst()}  {v_parts.join(separator: "  ")}"
  if analysis.audio.is_empty() {
    print f"  {dim()}Audio{rst()}  none"
  } else {
    for audio in analysis.audio {
      print f"  {dim()}Audio{rst()}  {render_audio_line(audio)}"
    }
  }
  let subs = if analysis.subs.is_empty() { "none" } else { analysis.subs.join(separator: "  ") }
  print f"  {dim()}Subs{rst()}   {subs}"
  let all_flags = analysis.video_flags + analysis.audio_flags
  if all_flags.is_empty() {
    print f"  {green()}{bold()}[OK]{rst()}"
  } else {
    var rendered: List[Str] = []
    for flag in all_flags {
      rendered += [render_flag(flag)]
    }
    print f"  {rendered.join(separator: "  ")}"
  }
  print ""
}

pure flag_weight(key: Str) -> Int {
  match key {
    "old_codec" => 8,
    "old_audio" => 7,
    "bloated" => 5,
    "thin" => 4,
    "low_audio_br" => 3,
    "interlaced" => 2,
    "mp3_audio" => 2,
    "not_h265" => 1,
    else => 0,
  }
}

## Total severity weight of a result's flags.
export pure flag_severity(result: ScanResult) -> Int {
  var total = 0
  for flag in result.analysis.video_flags + result.analysis.audio_flags {
    total += flag_weight(flag.split(":")[0])
  }
  total
}

pure path_key(path: Path) -> Str {
  path.normalize().display()
}

pure is_video_path(path: Path) -> Bool {
  var suffix = ""
  let name = path.name
  var i = name.byte_len() - 1
  while i >= 0 {
    let ch = name[i..i + 1]
    if ch == "." {
      suffix = name[i..].lower()
      break
    }
    i -= 1
  }
  match suffix {
    ".mkv" => true,
    ".mp4" => true,
    ".avi" => true,
    ".mov" => true,
    ".webm" => true,
    ".m4v" => true,
    ".ts" => true,
    ".wmv" => true,
    ".flv" => true,
    else => false,
  }
}

proc collect_walk(dir: Path, out: List[Path]) -> Result[List[Path], Error] {
  var collected = out
  match fs.children(dir) {
    Err(e) => Err(e),
    Ok(entries) => {
      for entry in entries {
        if entry.kind == "dir" {
          collected = collect_walk(entry.path, collected)?
        } else if entry.kind == "file" and is_video_path(entry.path) {
          collected += [entry.path]
        }
      }
      Ok(collected)
    }
  }
}

pure sort_paths(paths: List[Path]) -> List[Path] {
  var result: List[Path] = []
  for path in paths {
    var inserted = false
    var next: List[Path] = []
    for existing in result {
      if !inserted and path.display() < existing.display() {
        next += [path]
        inserted = true
      }
      next += [existing]
    }
    if !inserted {
      next += [path]
    }
    result = next
  }
  result
}

## Collects video files from paths, deduped by resolved path.
export proc collect_files(paths: List[Path]) -> Result[List[Path], Error] {
  var files: List[Path] = []
  var seen: List[Str] = []
  for path in paths {
    var candidates: List[Path] = []
    if path.is_dir() ?? false {
      candidates = sort_paths(collect_walk(path, [])?)
    } else if path.is_file() ?? false {
      if is_video_path(path) {
        candidates = [path]
      }
    } else {
      eprint f"Skipping missing path: {path.display()}"
      continue
    }
    for candidate in candidates {
      let key = path_key(candidate)
      if key not in seen {
        seen += [key]
        files += [candidate]
      }
    }
  }
  Ok(files)
}

pure sort_results(results: List[ScanResult]) -> List[ScanResult] {
  var sorted: List[ScanResult] = []
  for result in results {
    var inserted = false
    var next: List[ScanResult] = []
    for existing in sorted {
      if !inserted and flag_severity(result) > flag_severity(existing) {
        next += [result]
        inserted = true
      }
      next += [existing]
    }
    if !inserted {
      next += [result]
    }
    sorted = next
  }
  sorted
}

## Scans the given paths and prints the report.
export proc scan(paths: List[Path]) -> Result[Unit, Error] {
  let files = collect_files(paths)?
  if files.is_empty() {
    var labels: List[Str] = []
    for path in paths {
      labels += [path.display()]
    }
    print f"No video files found in {labels.join(separator: ", ")}"
    return Ok(())
  }
  var results: List[ScanResult] = []
  for file in files {
    let name = file.name
    let shown = if name.byte_len() > 60 { name[..60] } else { name }
    let _ = io.write_stdout(f"  probing {shown}...\r")
    let analyzed = probe.analyze(file)
    results += [ScanResult(name: name, analysis: analyzed)]
  }
  let _ = io.write_stdout((" ".repeat(70) ?? "") + "\r")
  let sorted = sort_results(results)
  print ""
  for result in sorted {
    print_result(result)
  }
  var flagged = 0
  for result in sorted {
    if !result.analysis.video_flags.is_empty() or !result.analysis.audio_flags.is_empty() {
      flagged += 1
    }
  }
  print f"{dim()}{sorted.len()} files scanned, {flagged} flagged.{rst()}"
  Ok(())
}
