##! Legacy preset encoder: reviewed encodes at named quality presets
##! with destructive in-place/delete modes behind fidelity gates.

use crop
use probe
use publish
use quality
use verified

## One legacy encode preset.
export type PresetT = {
  name: Str,
  desc: Str,
  encoder: Str,
  q: Int,
  bpp_ceiling: Float,
  bpp_target: Float,
  constant_bit_rate: Bool,
  crf: Int,
  scale: Int,
}

## Comparison quality preset names in registry order.
export const PRESET_NAMES: List[Str] = ["hq", "hq-720", "sq-720", "web", "uhq", "x265-hq"]

## Preset lookup returning an empty preset for unknown names.
export pure preset_or_empty(name: Str) -> PresetT {
  match name {
    "hq" => PresetT(name: "hq", desc: "H.265/VT q85 VBR cap 0.075 BPP 10-bit  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart", encoder: "vt", q: 85, bpp_ceiling: 0.075, bpp_target: 0.0, constant_bit_rate: false, crf: 0, scale: 0),
    "hq-720" => PresetT(name: "hq-720", desc: "H.265/VT q85 VBR cap 0.075 BPP 10-bit capped to 720p  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart", encoder: "vt", q: 85, bpp_ceiling: 0.075, bpp_target: 0.0, constant_bit_rate: false, crf: 0, scale: 720),
    "sq-720" => PresetT(name: "sq-720", desc: "H.265/VT q60 CQ 10-bit capped to 720p  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart", encoder: "vt", q: 60, bpp_ceiling: 0.0, bpp_target: 0.0, constant_bit_rate: false, crf: 0, scale: 720),
    "web" => PresetT(name: "web", desc: "H.265/VT fixed 0.013 BPP 10-bit size-preserving web re-encode  AAC-LC/AT source-capped  MP4  hvc1/faststart", encoder: "vt", q: -1, bpp_ceiling: 0.0, bpp_target: 0.013, constant_bit_rate: true, crf: 0, scale: 0),
    "uhq" => PresetT(name: "uhq", desc: "H.265/VT fixed 0.070 BPP 10-bit  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart", encoder: "vt", q: -1, bpp_ceiling: 0.0, bpp_target: 0.070, constant_bit_rate: true, crf: 0, scale: 0),
    "x265-hq" => PresetT(name: "x265-hq", desc: "libx265 CRF 22 slow 10-bit  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart", encoder: "x265", q: -1, bpp_ceiling: 0.0, bpp_target: 0.0, constant_bit_rate: false, crf: 22, scale: 0),
    else => PresetT(name: "", desc: "", encoder: "", q: -1, bpp_ceiling: 0.0, bpp_target: 0.0, constant_bit_rate: false, crf: 0, scale: 0),
  }
}

## Looks up a preset by name, or null.
export pure preset_for(name: Str) -> PresetT? {
  if name in PRESET_NAMES {
    preset_or_empty(name)
  } else {
    null
  }
}

## Formats a byte count for display.
export pure fmt_size(n: Int) -> Str {
  if n >= 1000000000 {
    f"{(n.float() / 1000000000.0).format(precision: 2)} GB"
  } else if n >= 1000000 {
    f"{(n.float() / 1000000.0).format(precision: 1)} MB"
  } else if n >= 1000 {
    f"{(n.float() / 1000.0).format(precision: 0)} KB"
  } else {
    f"{n} B"
  }
}

type ProgressStatus = {name: Str, percent: Float, fps: Float, has_fps: Bool, speed: Str}

## Live multi-task progress display state.
export type ProgressDisplay = {enabled: Bool, statuses: List[ProgressStatus], lines_rendered: Int, last_render_ns: Int}

## Creates a progress display.
export pure pd_new(enabled: Bool) -> ProgressDisplay {
  ProgressDisplay(enabled: enabled, statuses: [], lines_rendered: 0, last_render_ns: 0)
}

pure bar_string(percent: Float, width: Int) -> Str {
  var filled = probe.trunc_float(percent * width.float())
  if filled < 0 {
    filled = 0
  }
  if filled > width {
    filled = width
  }
  var out = ""
  var i = 0
  while i < filled {
    out += "█"
    i += 1
  }
  while i < width {
    out += "░"
    i += 1
  }
  out
}

proc terminal_columns() -> Int {
  let cols = env.get("COLUMNS") ?? ""
  var parsed = 100
  var value = 0
  var i = 0
  var valid = cols != ""
  while i < cols.byte_len() {
    let ch = cols[i..i + 1]
    if ch < "0" or ch > "9" {
      valid = false
    } else {
      value = value * 10 + ((bytes.from_text(ch).byte_at(0) ?? 48) - 48)
    }
    i += 1
  }
  if valid and value > 0 {
    parsed = value
  }
  if parsed < 40 {
    parsed = 40
  }
  parsed
}

pure pad_left(text: Str, width: Int) -> Str {
  var out = text
  while out.byte_len() < width {
    out = " " + out
  }
  out
}

pure pad_right(text: Str, width: Int) -> Str {
  var out = text
  while out.byte_len() < width {
    out += " "
  }
  out
}

pure truncate_middle(text: Str, max_len: Int) -> Str {
  if text.byte_len() <= max_len {
    return text
  }
  if max_len <= 3 {
    return text[..max_len]
  }
  let head = (max_len - 3) / 2
  let tail_len = max_len - 3 - head
  text[..head] + "..." + text[text.byte_len() - tail_len..]
}

pure fit_line(line: Str, columns: Int) -> Str {
  var limit = columns - 1
  if limit < 1 {
    limit = 1
  }
  if line.byte_len() <= limit {
    line
  } else {
    line[..limit]
  }
}

pure progress_line(status: ProgressStatus, pct: Float, columns: Int) -> Str {
  for bar_w in [24, 18, 12, 8] {
    let bar = bar_string(pct, bar_w)
    var speed = status.speed
    if speed == "" {
      speed = "-"
    }
    var fps_text = "-"
    if status.has_fps {
      fps_text = status.fps.format(precision: 1)
    }
    let prefix = f"  [{bar}] {pad_left((pct * 100.0).format(precision: 1), 5)}% {pad_left(fps_text, 7)} {pad_left(speed, 7)}  "
    let name_len = columns - prefix.byte_len() - 1
    if name_len >= 12 or bar_w == 8 {
      return fit_line(prefix + truncate_middle(status.name, if name_len > 1 { name_len } else { 1 }), columns)
    }
  }
  ""
}

pure progress_header(columns: Int) -> Str {
  fit_line(pad_right("  Progress", 35) + "     FPS   Speed  File", columns)
}

proc clear_display(display: ProgressDisplay) -> ProgressDisplay {
  if display.lines_rendered > 0 {
    let esc = (bytes.from_ints([27])?).utf8() ?? ""
    let _ = io.write_stdout(f"{esc}[{display.lines_rendered}F{esc}[J")
  }
  ProgressDisplay(enabled: display.enabled, statuses: display.statuses, lines_rendered: 0, last_render_ns: display.last_render_ns)
}

proc render_display(display: ProgressDisplay, force: Bool) -> ProgressDisplay {
  var now_ns = 0
  match time.monotonic() {
    Ok(value) => {
      now_ns = value
    }
    Err(_) => {}
  }
  if !force and now_ns - display.last_render_ns < 500000000 {
    return display
  }
  var cleared = clear_display(display)
  if cleared.statuses.is_empty() {
    return ProgressDisplay(enabled: cleared.enabled, statuses: cleared.statuses, lines_rendered: 0, last_render_ns: now_ns)
  }
  let columns = terminal_columns()
  var lines: List[Str] = [progress_header(columns)]
  var ordered: List[ProgressStatus] = []
  for status in cleared.statuses {
    var result: List[ProgressStatus] = []
    var inserted = false
    for existing in ordered {
      if !inserted and status.name.lower() < existing.name.lower() {
        result += [status]
        inserted = true
      }
      result += [existing]
    }
    if !inserted {
      result += [status]
    }
    ordered = result
  }
  for status in ordered {
    var pct = status.percent
    if pct > 1.0 {
      pct = 1.0
    }
    lines += [progress_line(status, pct, columns)]
  }
  let _ = io.write_stdout(lines.join(separator: "\n") + "\n")
  ProgressDisplay(enabled: cleared.enabled, statuses: cleared.statuses, lines_rendered: lines.len(), last_render_ns: now_ns)
}

proc pd_start(display: ProgressDisplay, name: Str) -> ProgressDisplay {
  var statuses: List[ProgressStatus] = []
  for status in display.statuses {
    if status.name != name {
      statuses += [status]
    }
  }
  statuses += [ProgressStatus(name: name, percent: 0.0, fps: 0.0, has_fps: false, speed: "")]
  var out = ProgressDisplay(enabled: display.enabled, statuses: statuses, lines_rendered: display.lines_rendered, last_render_ns: display.last_render_ns)
  if out.enabled {
    out = render_display(out, true)
  } else {
    print f"Start:  {name}"
  }
  out
}

## Registers a task as running and renders.
export proc pd_start_task(display: ProgressDisplay, name: Str) -> ProgressDisplay {
  pd_start(display, name)
}

## Updates a task's progress and throttled-renders.
export proc pd_update(display: ProgressDisplay, name: Str, percent: Float, fps_value: Float, has_fps: Bool, speed: Str) -> ProgressDisplay {
  var statuses: List[ProgressStatus] = []
  for status in display.statuses {
    if status.name == name {
      var pct = status.percent
      if percent > pct {
        pct = percent
      }
      statuses += [ProgressStatus(name: name, percent: pct, fps: fps_value, has_fps: has_fps, speed: speed)]
    } else {
      statuses += [status]
    }
  }
  var out = ProgressDisplay(enabled: display.enabled, statuses: statuses, lines_rendered: display.lines_rendered, last_render_ns: display.last_render_ns)
  if out.enabled {
    out = render_display(out, false)
  }
  out
}

proc pd_remove(display: ProgressDisplay, name: Str) -> ProgressDisplay {
  var statuses: List[ProgressStatus] = []
  for status in display.statuses {
    if status.name != name {
      statuses += [status]
    }
  }
  ProgressDisplay(enabled: display.enabled, statuses: statuses, lines_rendered: display.lines_rendered, last_render_ns: display.last_render_ns)
}

## Finishes a task, printing its final line.
export proc pd_finish(display: ProgressDisplay, name: Str, message: Str) -> ProgressDisplay {
  var out = pd_remove(display, name)
  if out.enabled {
    out = clear_display(out)
    print $message
    out = render_display(out, true)
  } else {
    print $message
  }
  out
}

## Fails a task, printing its failure to stderr.
export proc pd_fail(display: ProgressDisplay, name: Str, message: Str) -> ProgressDisplay {
  var out = pd_remove(display, name)
  if out.enabled {
    out = clear_display(out)
    eprint $message
    out = render_display(out, true)
  } else {
    eprint $message
  }
  out
}

## Clears any rendered progress lines.
export proc pd_close(display: ProgressDisplay) -> ProgressDisplay {
  if display.enabled {
    let _ = clear_display(display)
  }
  ProgressDisplay(enabled: display.enabled, statuses: display.statuses, lines_rendered: 0, last_render_ns: display.last_render_ns)
}

proc drain_stderr(child: ProcessHandle, collected: List[Bytes]) -> List[Bytes] {
  var out = collected
  var done = false
  while !done {
    match child.read_stderr(max_bytes: 65536, timeout: time.seconds(0)) {
      Ok(null) => {
        done = true
      }
      Ok(chunk) => {
        match chunk {
          null => {
            done = true
          }
          value => {
            out += [value ?? bytes.from_text("")]
          }
        }
      }
      Err(_) => {
        done = true
      }
    }
  }
  out
}

## Result of one ffmpeg encode run.
export type EncodeOutcome = {ok: Bool, stderr: Str, display: ProgressDisplay}

## Runs an encode command, rendering progress from its pipe output.
export proc run_encode(cmd: List[Str], duration: Float, label: Str, display: ProgressDisplay) -> EncodeOutcome {
  var current = display
  let command = process.command_argv(cmd[0], cmd)
  let spawned = process.spawn_duplex(command: command, lifetime: time.seconds(604800))
  let child = match spawned {
    Ok(value) => value,
    Err(e) => {
      return EncodeOutcome(ok: false, stderr: e.message, display: current)
    }
  }
  var stderr_chunks: List[Bytes] = []
  var out_time_us_text = ""
  var fps_text = ""
  var speed_text = ""
  var have_fields = false
  var stdout_eof = false
  while !stdout_eof {
    match child.read_stdout_line(max_bytes: 65536, timeout: time.seconds(1)) {
      Ok(null) => {
        stdout_eof = true
      }
      Ok(maybe_line) => {
        match maybe_line {
          null => {
            stdout_eof = true
          }
          value => {
            let raw_line = (value ?? bytes.from_text("")).decode_lossy().trim()
            if raw_line != "" and "=" in raw_line {
              let parts = raw_line.split("=")
              if parts.len() >= 2 {
                let key = parts[0]
                let field_value = raw_line[key.byte_len() + 1..]
                have_fields = true
                var is_progress = false
                if key == "out_time_us" {
                  out_time_us_text = field_value
                } else if key == "fps" {
                  fps_text = field_value
                } else if key == "speed" {
                  speed_text = field_value
                } else if key == "progress" {
                  is_progress = true
                }
                if is_progress {
                  if out_time_us_text != "" and out_time_us_text != "N/A" and duration > 0.0 {
                    let secs = probe.to_float(out_time_us_text) / 1000000.0
                    var pct = secs / duration
                    if pct > 1.0 {
                      pct = 1.0
                    }
                    if label != "" {
                      var has_fps = false
                      var fps_value = 0.0
                      if fps_text != "" and fps_text != "N/A" {
                        has_fps = true
                        fps_value = probe.to_float(fps_text)
                      }
                      current = pd_update(current, label, pct, fps_value, has_fps, speed_text)
                    } else {
                      let bar = bar_string(pct, 34)
                      let _ = io.write_stdout(f"\r  [{bar}] {pad_left((pct * 100.0).format(precision: 1), 5)}%")
                    }
                  }
                  out_time_us_text = ""
                  fps_text = ""
                  speed_text = ""
                  have_fields = false
                }
              }
            }
          }
        }
      }
      Err(e) => {
        if !(e is Timeout) {
          stdout_eof = true
        }
      }
    }
    stderr_chunks = drain_stderr(child, stderr_chunks)
  }
  if have_fields and out_time_us_text != "" and out_time_us_text != "N/A" and duration > 0.0 {
    let secs = probe.to_float(out_time_us_text) / 1000000.0
    var pct = secs / duration
    if pct > 1.0 {
      pct = 1.0
    }
    if label != "" {
      var has_fps = false
      var fps_value = 0.0
      if fps_text != "" and fps_text != "N/A" {
        has_fps = true
        fps_value = probe.to_float(fps_text)
      }
      current = pd_update(current, label, pct, fps_value, has_fps, speed_text)
    } else {
      let bar = bar_string(pct, 34)
      let _ = io.write_stdout(f"\r  [{bar}] {pad_left((pct * 100.0).format(precision: 1), 5)}%")
    }
  }
  if label == "" {
    print ""
  }
  let _ = child.close_stdin()
  var drained = false
  while !drained {
    match child.read_stderr(max_bytes: 65536) {
      Ok(null) => {
        drained = true
      }
      Ok(maybe_chunk) => {
        match maybe_chunk {
          null => {
            drained = true
          }
          value => {
            stderr_chunks += [value ?? bytes.from_text("")]
          }
        }
      }
      Err(_) => {
        drained = true
      }
    }
  }
  var stderr_text = ""
  for chunk in stderr_chunks {
    stderr_text += chunk.decode_lossy()
  }
  match wait child {
    Ok(status) => EncodeOutcome(ok: (status.exit_code() ?? 1) == 0, stderr: stderr_text, display: current),
    Err(e) => EncodeOutcome(ok: false, stderr: e.message, display: current),
  }
}

## Selected audio and subtitle streams for an encode.
export type TrackSelection = {audio: List[probe.ProbeStream], subtitles: List[probe.ProbeStream]}

## One encode task: source, destination, and selected tracks.
export type EncodeTask = {
  src: Path,
  dst: Path,
  info: probe.ProbeInfo,
  duration: Float,
  audio_streams: List[probe.ProbeStream],
  subtitle_streams: List[probe.ProbeStream],
  crop_rect: crop.CropRect?,
  src_identity: publish.SourceIdentity?,
  selection_explicit: Bool,
}

const LOSSLESS_MOV_TEXT: List[Str] = ["subrip", "srt", "webvtt", "mov_text", "text", "ttml"]
const SIDECAR_CODECS: List[Str] = ["dvd_subtitle", "vobsub"]

proc is_interactive() -> Bool {
  unix.isatty()
}

proc prompt_line(prompt: Str) -> Str {
  let _ = io.write_stdout(prompt)
  match io.stdin_line() {
    Ok(line) => line ?? "",
    Err(_) => "",
  }
}

pure stream_language(stream_value: probe.ProbeStream) -> Str {
  var text = probe.to_str(probe.map_get(stream_value.tags, "language"))
  if text == "" {
    text = "und"
  }
  text
}

pure stream_title(stream_value: probe.ProbeStream) -> Str {
  let title = probe.to_str(probe.map_get(stream_value.tags, "title")).trim()
  if title == "" {
    ""
  } else {
    f" ({title})"
  }
}

pure describe_audio(num: Int, stream_value: probe.ProbeStream) -> Str {
  var ch_label = f"{stream_value.channels}ch"
  if stream_value.channels == 1 {
    ch_label = "mono"
  } else if stream_value.channels == 2 {
    ch_label = "stereo"
  } else if stream_value.channels == 6 {
    ch_label = "5.1"
  } else if stream_value.channels == 8 {
    ch_label = "7.1"
  } else if stream_value.channels == 0 {
    ch_label = "?"
  }
  var br = ""
  if stream_value.bit_rate != 0 {
    br = f", {probe.trunc_float(stream_value.bit_rate.float() / 1000.0 + 0.5)} kbps"
  }
  f"  {num}. stream {stream_value.index}: {stream_language(stream_value)} {stream_value.codec_name} {ch_label}{br}{stream_title(stream_value)}"
}

pure describe_subtitle(num: Int, stream_value: probe.ProbeStream) -> Str {
  let codec = stream_value.codec_name.lower()
  var note = ""
  if codec in SIDECAR_CODECS {
    note = " -> sidecar .mks"
  }
  f"  {num}. {stream_language(stream_value)} {codec}{note}"
}

pure parse_csv_numbers(value: Str, max_num: Int, allow_none: Bool) -> List[Int] {
  let raw = value.trim().lower()
  if allow_none and (raw == "0" or raw == "none" or raw == "no") {
    return []
  }
  var nums: List[Int] = []
  var invalid = raw == ""
  for part in raw.split(",") {
    let token = part.trim()
    if token == "" {
      continue
    }
    if token == "" {
      invalid = true
      break
    }
    var num = 0
    var digits_ok = true
    var i = 0
    while i < token.byte_len() {
      let ch = token[i..i + 1]
      if ch < "0" or ch > "9" {
        digits_ok = false
      } else {
        num = num * 10 + ((bytes.from_text(ch).byte_at(0) ?? 48) - 48)
      }
      i += 1
    }
    if !digits_ok or num < 1 or num > max_num or num in nums {
      invalid = true
      break
    }
    nums += [num]
  }
  if invalid {
    [-1]
  } else {
    nums
  }
}

proc choose_streams(label: Str, streams: List[probe.ProbeStream], default_nums: List[Int], is_audio: Bool, allow_none: Bool, check_compatible: Bool) -> List[probe.ProbeStream] {
  if streams.is_empty() {
    return []
  }
  print f"{label} tracks:"
  var position = 0
  for stream_value in streams {
    position += 1
    if is_audio {
      print $describe_audio(position, stream_value)
    } else {
      print $describe_subtitle(position, stream_value)
    }
  }
  var default_text = ""
  for num in default_nums {
    if default_text != "" {
      default_text += ","
    }
    default_text += f"{num}"
  }
  var prompt = f"Keep {label.lower()} tracks [{default_text}]"
  if allow_none {
    prompt += " (0 for none)"
  }
  prompt += ": "
  while true {
    let answer = prompt_line(prompt)
    var nums = default_nums
    if answer.trim() != "" {
      nums = parse_csv_numbers(answer, streams.len(), allow_none)
    }
    if nums.len() == 1 and nums[0] == -1 {
      print f"Enter comma-separated numbers from 1 to {streams.len()}."
      continue
    }
    var selected: List[probe.ProbeStream] = []
    for num in nums {
      selected += [streams[num - 1]]
    }
    if check_compatible {
      var incompatible: List[Str] = []
      for stream_value in selected {
        let codec = stream_value.codec_name.lower()
        if !(codec in LOSSLESS_MOV_TEXT or codec in SIDECAR_CODECS) and !(codec in incompatible) {
          incompatible += [codec]
        }
      }
      if !incompatible.is_empty() {
        var sorted_bad: List[Str] = []
        for bad in incompatible {
          var result: List[Str] = []
          var inserted = false
          for existing in sorted_bad {
            if !inserted and bad < existing {
              result += [bad]
              inserted = true
            }
            result += [existing]
          }
          if !inserted {
            result += [bad]
          }
          sorted_bad = result
        }
        print f"Cannot keep these subtitle codecs in MP4 or supported sidecars: {sorted_bad.join(separator: ", ")}."
        continue
      }
    }
    return selected
  }
}

pure preserve_subtitle_streams(info: probe.ProbeInfo) -> List[probe.ProbeStream] {
  var out: List[probe.ProbeStream] = []
  for stream_value in probe.subtitle_streams(info) {
    let codec = stream_value.codec_name.lower()
    if codec in LOSSLESS_MOV_TEXT or codec in SIDECAR_CODECS {
      out += [stream_value]
    }
  }
  out
}

pure default_subtitle_streams(info: probe.ProbeInfo) -> List[probe.ProbeStream] {
  var out: List[probe.ProbeStream] = []
  for stream_value in probe.subtitle_streams(info) {
    let codec = stream_value.codec_name.lower()
    let language = stream_language(stream_value).lower()
    if codec in probe.TEXT_SUB_CODECS and (language == "en" or language == "eng" or language == "english") {
      out += [stream_value]
    }
  }
  out
}

## Selects audio/subtitle tracks, prompting on a terminal.
export proc select_tracks(info: probe.ProbeInfo, preserve_all: Bool) -> TrackSelection {
  let interactive = is_interactive()
  if !interactive {
    if preserve_all {
      return TrackSelection(audio: probe.audio_streams(info), subtitles: preserve_subtitle_streams(info))
    }
    return TrackSelection(audio: first_or_empty(probe.audio_streams(info)), subtitles: default_subtitle_streams(info))
  }
  var audio = first_or_empty(probe.audio_streams(info))
  if probe.audio_streams(info).len() > 1 {
    audio = choose_streams("Audio", probe.audio_streams(info), [1], true, false, false)
  }
  var default_sub_nums: List[Int] = []
  var position = 0
  for stream_value in probe.subtitle_streams(info) {
    position += 1
    let codec = stream_value.codec_name.lower()
    if codec in LOSSLESS_MOV_TEXT or codec in SIDECAR_CODECS {
      default_sub_nums += [position]
    }
  }
  let subtitles = choose_streams("Subtitle", probe.subtitle_streams(info), default_sub_nums, false, true, true)
  TrackSelection(audio: audio, subtitles: subtitles)
}

pure first_or_empty(streams: List[probe.ProbeStream]) -> List[probe.ProbeStream] {
  if streams.is_empty() {
    []
  } else {
    [streams[0]]
  }
}

proc check_source_quality(src: Path, info: probe.ProbeInfo, assume_yes: Bool) -> Bool {
  let analysis = match probe.analyze_info(src, info) {
    Ok(value) => value,
    Err(_) => {
      return true
    }
  }
  match analysis.error {
    null => {}
    value => {
      return true
    }
  }
  let first = probe.first_video(info)
  match first {
    null => {}
    value => {
      let codec = (value ?? info.streams[0]).codec_name
      if codec == "h264" or codec == "vp8" or codec == "vp9" or codec == "av1" {
        return true
      }
    }
  }
  let video_info = match analysis.video {
    null => {
      return true
    }
    value => value ?? probe.VideoInfo(codec_name: "", codec: "", tier: "", width: 0, height: 0, fps: "", fps_raw: 0.0, br_mbps: 0.0, bpp: 0.0, bit_depth: 0, field_order: ""),
  }
  let score = probe.quality_score(video_info, analysis.video_flags)
  if score.score < 72 {
    return true
  }
  var level = "already a decent encode"
  if score.score >= 85 {
    level = "already excellent"
  }
  if assume_yes {
    print f"  Quality score: {score.score}/100 — {score.reasons.join(separator: ", ")}"
    print f"  Source looks {level}; forcing encode because --yes was provided."
    return true
  }
  print f"Skipping quality source: {src.name}"
  print f"  Quality score: {score.score}/100 — {score.reasons.join(separator: ", ")}"
  print f"  Source looks {level}. Use --yes to force a re-encode."
  false
}


## Whether a stream carries HDR color.
export pure is_hdr_value(video_stream: probe.ProbeStream) -> Bool {
  video_stream.color_transfer.lower() in probe.HDR_TRANSFERS
}

pure default_sdr_color(video_stream: probe.ProbeStream, field: Str) -> Str {
  var raw = ""
  if field == "color_space" {
    raw = video_stream.color_space
  } else if field == "color_primaries" {
    raw = video_stream.color_primaries
  } else if field == "color_transfer" {
    raw = video_stream.color_transfer
  }
  let value = raw.lower()
  if value != "" and value != "unknown" and value != "unspecified" {
    return value
  }
  if video_stream.width != 0 and video_stream.width <= 720 {
    "smpte170m"
  } else {
    "bt709"
  }
}

proc encode_color_args(video_stream: probe.ProbeStream, hdr_policy: Str) -> Result[List[Str], Str] {
  let trc = video_stream.color_transfer.lower()
  if trc in probe.HDR_TRANSFERS {
    if hdr_policy == "abort" {
      return Err("HDR source requires --hdr-policy retag or --hdr-policy tonemap")
    }
    return Ok(["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv"])
  }
  let range_tag = video_stream.color_range.lower()
  var out_range = "tv"
  if range_tag == "tv" or range_tag == "pc" {
    out_range = range_tag
  }
  Ok(["-colorspace", default_sdr_color(video_stream, "color_space"), "-color_primaries", default_sdr_color(video_stream, "color_primaries"), "-color_trc", default_sdr_color(video_stream, "color_transfer"), "-color_range", out_range])
}

pure pixel_chroma(pix_fmt: Str) -> Str {
  let normalized = pix_fmt.lower()
  for token in ["yuv444", "yuvj444", "yuva444", "ayuv", "nv24", "p410"] {
    if token in normalized {
      return "444"
    }
  }
  for token in ["yuv422", "yuvj422", "yuva422", "p210", "nv16", "uyvy422", "v210"] {
    if token in normalized {
      return "422"
    }
  }
  for token in ["yuv420", "yuvj420", "yuva420", "p010", "nv12"] {
    if token in normalized {
      return "420"
    }
  }
  "unknown"
}

pure pixel_bit_depth(pix_fmt: Str) -> Int {
  let normalized = pix_fmt.lower()
  for depth in [16, 14, 12, 11, 10, 9] {
    if f"{depth}" in normalized {
      return depth
    }
  }
  8
}

type PixProfile = {pix_fmt: Str, profile: Str}

proc videotoolbox_format(video_stream: probe.ProbeStream?) -> Result[PixProfile, Str] {
  let pix_fmt = match video_stream {
    null => "",
    value => (value ?? videotoolbox_format_default()).pix_fmt,
  }
  let chroma = pixel_chroma(pix_fmt)
  let bit_depth = pixel_bit_depth(pix_fmt)
  if bit_depth > 10 {
    return Err(f"VideoToolbox cannot preserve {bit_depth}-bit source pixel format '{pix_fmt}'; use a format-preserving software encoder for this source")
  }
  if chroma == "422" {
    return Ok(PixProfile(pix_fmt: "p210le", profile: "main42210"))
  }
  if chroma == "420" or pix_fmt == "" {
    return Ok(PixProfile(pix_fmt: "p010le", profile: "main10"))
  }
  Err(f"VideoToolbox cannot preserve {(if chroma == "444" { "4:4:4 " } else { "" })}source pixel format '{pix_fmt}'; use a format-preserving software encoder for this source")
}

pure videotoolbox_format_default() -> probe.ProbeStream {
  probe.ProbeStream(index: 0, codec_type: "video", codec_name: "", profile: "", width: 0, height: 0, pix_fmt: "", bits_per_raw_sample: "", avg_frame_rate: "", r_frame_rate: "", field_order: "", bit_rate: 0, color_transfer: "", color_primaries: "", color_space: "", color_range: "", channels: 0, channel_layout: "", disposition: {}, tags: {}, raw: {})
}

proc x265_format(video_stream: probe.ProbeStream?, destructive: Bool) -> Result[PixProfile, Str] {
  if !destructive {
    return Ok(PixProfile(pix_fmt: "yuv420p10le", profile: "main10"))
  }
  let pix_fmt = match video_stream {
    null => "",
    value => (value ?? videotoolbox_format_default()).pix_fmt,
  }
  let chroma = pixel_chroma(pix_fmt)
  let bit_depth = pixel_bit_depth(pix_fmt)
  if bit_depth > 10 {
    return Err(f"x265 cannot preserve {bit_depth}-bit source pixel format '{pix_fmt}'; use a format-preserving encoder for this source")
  }
  if chroma == "420" or pix_fmt == "" {
    return Ok(PixProfile(pix_fmt: "yuv420p10le", profile: "main10"))
  }
  if chroma == "422" {
    return Ok(PixProfile(pix_fmt: "yuv422p10le", profile: "main422-10"))
  }
  if chroma == "444" {
    return Ok(PixProfile(pix_fmt: "yuv444p10le", profile: "main444-10"))
  }
  Err(f"x265 cannot preserve source pixel format '{pix_fmt}'; use a format-preserving encoder for this source")
}

pure hdr_tonemap_filter(pixel_format: Str) -> Str {
  f"zscale=t=linear:npl=100,format=gbrpf32le,tonemap=tonemap=hable:desat=0,zscale=t=bt709:p=bt709:m=bt709:r=tv,format={pixel_format}"
}

pure audio_ordinal(info: probe.ProbeInfo, audio_stream: probe.ProbeStream) -> Int {
  var ordinal = 0
  for stream_value in probe.audio_streams(info) {
    if stream_value.index == audio_stream.index {
      return ordinal
    }
    ordinal += 1
  }
  0
}

pure mp4_subtitle_streams(subtitle_streams: List[probe.ProbeStream]) -> List[probe.ProbeStream] {
  var out: List[probe.ProbeStream] = []
  for stream_value in subtitle_streams {
    if stream_value.codec_name.lower() in LOSSLESS_MOV_TEXT {
      out += [stream_value]
    }
  }
  out
}

pure sidecar_subtitle_streams(subtitle_streams: List[probe.ProbeStream]) -> List[probe.ProbeStream] {
  var out: List[probe.ProbeStream] = []
  for stream_value in subtitle_streams {
    if stream_value.codec_name.lower() in SIDECAR_CODECS {
      out += [stream_value]
    }
  }
  out
}

pure mp4_sub_args(subtitle_streams: List[probe.ProbeStream]) -> List[Str] {
  let selected = mp4_subtitle_streams(subtitle_streams)
  if selected.is_empty() {
    return []
  }
  var args: List[Str] = []
  for stream_value in selected {
    args += ["-map", f"0:{stream_value.index}"]
  }
  args += ["-c:s", "mov_text"]
  args
}

pure safe_sidecar_part(value: Str) -> Str {
  var safe = ""
  var i = 0
  while i < value.trim().byte_len() {
    let ch = value.trim()[i..i + 1]
    let lower = ch.lower()
    if (lower >= "a" and lower <= "z") or (lower >= "0" and lower <= "9") {
      safe += lower
    } else {
      safe += "-"
    }
    i += 1
  }
  var cleaned = ""
  for part in safe.split("-") {
    if part != "" {
      if cleaned != "" {
        cleaned += "-"
      }
      cleaned += part
    }
  }
  if cleaned == "" {
    "und"
  } else {
    cleaned
  }
}

## Final sidecar path for a subtitle stream beside a destination.
export pure subtitle_sidecar_path(dst: Path, stream_value: probe.ProbeStream) -> Path {
  let lang = safe_sidecar_part(stream_language(stream_value))
  dst.parent / f"{verified.stem_of(dst.name)}.s{stream_value.index}.{lang}.mks"
}

proc sidecar_codec_matches(path: Path, stream_value: probe.ProbeStream) -> Bool {
  match probe.ffprobe(path) {
    Err(_) => false,
    Ok(info) => {
      let codecs = probe.subtitle_streams(info)
      codecs.len() == 1 and codecs[0].codec_name.lower() == stream_value.codec_name.lower()
    }
  }
}

proc extract_one_sidecar(src: Path, stream_value: probe.ProbeStream, out: Path) -> Result[Unit, Str] {
  let cmd = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", src.display(), "-map", f"0:{stream_value.index}", "-c:s", "copy", "-f", "matroska", out.display()]
  match quality.qrun(cmd) {
    Ok(_) => {}
    Err(message) => {
      let _ = out.remove()
      return Err(message)
    }
  }
  var intact = false
  match fs.stat(out) {
    Ok(st) => {
      intact = st.size > 0
    }
    Err(_) => {}
  }
  if !intact or !sidecar_codec_matches(out, stream_value) {
    let _ = out.remove()
    return Err(f"sidecar for stream {stream_value.index} is missing, empty, or corrupt")
  }
  Ok(())
}

type SidecarOutcome = {ok: Bool, stderr: Str, staged: List[Path]}

proc extract_sidecars(src: Path, dst: Path, subtitle_streams: List[probe.ProbeStream], stage_dir: Path?) -> SidecarOutcome {
  let sidecar_streams = sidecar_subtitle_streams(subtitle_streams)
  if sidecar_streams.is_empty() {
    return SidecarOutcome(ok: true, stderr: "", staged: [])
  }
  var final_paths: List[Path] = []
  for stream_value in sidecar_streams {
    final_paths += [subtitle_sidecar_path(dst, stream_value)]
  }
  match stage_dir {
    null => {
      let scratch = match fs.temp_sibling(dst.parent / ".movies-encode-sidecars-") {
        Ok(value) => value,
        Err(e) => {
          return SidecarOutcome(ok: false, stderr: e.message, staged: [])
        }
      }
      match scratch.mkdir(parents: false) {
        Ok(_) => {}
        Err(e) => {
          return SidecarOutcome(ok: false, stderr: e.message, staged: [])
        }
      }
      var outputs: List[Path] = []
      for final_path in final_paths {
        outputs += [scratch / final_path.name]
      }
      var failure = ""
      var index = 0
      while index < sidecar_streams.len() and failure == "" {
        match extract_one_sidecar(src, sidecar_streams[index], outputs[index]) {
          Ok(_) => {}
          Err(message) => {
            failure = message
          }
        }
        index += 1
      }
      if failure != "" {
        quality.remove_tree(scratch)
        return SidecarOutcome(ok: false, stderr: failure, staged: [])
      }
      var pairs: List[publish.PublishPair] = []
      var pair_index = 0
      while pair_index < outputs.len() {
        pairs += [publish.PublishPair(staged: outputs[pair_index], output: final_paths[pair_index])]
        pair_index += 1
      }
      for output in outputs {
        match publish.fsync_file(output) {
          Ok(_) => {}
          Err(e) => {
            quality.remove_tree(scratch)
            return SidecarOutcome(ok: false, stderr: e.message, staged: [])
          }
        }
      }
      match publish.publish_outputs(pairs) {
        Ok(_) => {
          quality.remove_tree(scratch)
          SidecarOutcome(ok: true, stderr: "", staged: final_paths)
        }
        Err(message) => {
          quality.remove_tree(scratch)
          SidecarOutcome(ok: false, stderr: message, staged: [])
        }
      }
    }
    value => {
      let stage = value ?? dst.parent
      var outputs: List[Path] = []
      for final_path in final_paths {
        outputs += [stage / final_path.name]
      }
      var index = 0
      while index < sidecar_streams.len() {
        match extract_one_sidecar(src, sidecar_streams[index], outputs[index]) {
          Ok(_) => {}
          Err(message) => {
            return SidecarOutcome(ok: false, stderr: message, staged: [])
          }
        }
        index += 1
      }
      SidecarOutcome(ok: true, stderr: "", staged: outputs)
    }
  }
}

## Builds the ffmpeg command for one encode.
export proc build_cmd(src: Path, dst: Path, preset: PresetT, info: probe.ProbeInfo, hdr_policy: Str, audio_streams: List[probe.ProbeStream], subtitle_streams: List[probe.ProbeStream], crop_rect: crop.CropRect?, destructive: Bool) -> Result[List[Str], Str] {
  let video_opt = probe.first_video(info)
  let video_stream = match video_opt {
    null => videotoolbox_format_default(),
    value => value ?? videotoolbox_format_default(),
  }
  let has_video = match video_opt {
    null => false,
    value => true,
  }
  var col_args: List[Str] = ["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv"]
  if has_video {
    col_args = match encode_color_args(video_stream, hdr_policy) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
  }
  var fps = 0.0
  if has_video {
    fps = probe.parse_fps(video_stream.avg_frame_rate)
    if fps == 0.0 {
      fps = probe.parse_fps(video_stream.r_frame_rate)
    }
  }
  let encoder = preset.encoder
  var vt_pix = ""
  var vt_profile = ""
  var x265_pix = ""
  var x265_profile = ""
  if encoder == "vt" {
    let formatted = match videotoolbox_format(video_opt) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    vt_pix = formatted.pix_fmt
    vt_profile = formatted.profile
  } else {
    let formatted = match x265_format(video_opt, destructive) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    x265_pix = formatted.pix_fmt
    x265_profile = formatted.profile
  }
  let field_order = video_stream.field_order.lower()
  let is_interlaced = has_video and field_order != "" and field_order != "progressive" and field_order != "unknown"
  var vf_filters: List[Str] = []
  match crop_rect {
    null => {}
    rect => {
      vf_filters += [crop.ffmpeg_filter(rect ?? crop.CropRect(width: 0, height: 0, x: 0, y: 0))]
    }
  }
  if has_video and is_hdr_value(video_stream) and hdr_policy == "tonemap" {
    var tonemap_pix = vt_pix
    if tonemap_pix == "" {
      tonemap_pix = "p010le"
    }
    vf_filters += [hdr_tonemap_filter(tonemap_pix)]
  }
  if is_interlaced {
    vf_filters += ["bwdif=mode=send_field"]
  }
  if preset.scale > 0 {
    vf_filters += [f"scale='if(gt(iw,ih),-2,min(iw,{preset.scale}))':'if(gt(iw,ih),min(ih,{preset.scale}),-2)'"]
  }
  var gop_frames = 240
  if fps != 0.0 {
    var rate = fps
    if is_interlaced {
      rate = fps * 2.0
    }
    gop_frames = probe.trunc_float(rate * 10.0)
    if gop_frames < 1 {
      gop_frames = 1
    }
  }
  var video_args: List[Str] = []
  if encoder == "vt" {
    var w = video_stream.width
    var h = video_stream.height
    match crop_rect {
      null => {}
      rect => {
        let r = rect ?? crop.CropRect(width: 0, height: 0, x: 0, y: 0)
        w = r.width
        h = r.height
      }
    }
    var bitrate_args: List[Str] = []
    var maxrate_args: List[Str] = []
    if w != 0 and h != 0 and fps != 0.0 {
      var output_fps = fps
      if is_interlaced {
        output_fps = fps * 2.0
      }
      if preset.bpp_target > 0.0 {
        bitrate_args += ["-b:v", f"{probe.trunc_float(preset.bpp_target * w.float() * h.float() * output_fps)}"]
        if preset.constant_bit_rate {
          bitrate_args += ["-constant_bit_rate", "true"]
        }
      }
      if preset.bpp_ceiling > 0.0 {
        let cap = probe.trunc_float(preset.bpp_ceiling * w.float() * h.float() * output_fps)
        maxrate_args += ["-maxrate", f"{cap}", "-bufsize", f"{cap * 4}"]
      }
    }
    video_args = ["-c:v", "hevc_videotoolbox", "-tag:v", "hvc1"]
    if preset.q >= 0 {
      video_args += ["-q:v", f"{preset.q}"]
    }
    video_args += bitrate_args
    video_args += ["-profile:v", vt_profile, "-pix_fmt", vt_pix]
    video_args += col_args
    video_args += ["-spatial_aq", "1", "-fps_mode", "passthrough", "-prio_speed", "false", "-g", f"{gop_frames}", "-force_key_frames", "chapters"]
    video_args += maxrate_args
  } else {
    let x265_params = f"aq-mode=3:aq-strength=0.8:psy-rd=2.0:psy-rdoq=1.0:no-open-gop=1:keyint={gop_frames}"
    video_args = ["-c:v", "libx265", "-tag:v", "hvc1", "-crf", f"{preset.crf}", "-preset", "slow", "-profile:v", x265_profile, "-pix_fmt", x265_pix]
    video_args += col_args
    video_args += ["-x265-params", x265_params, "-fps_mode", "passthrough", "-force_key_frames", "chapters"]
  }
  var cmd: List[Str] = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-stats_period", "1", "-progress", "pipe:1", "-i", src.display(), "-map", "0:V:0"]
  var audio_args: List[Str] = []
  var out_idx = 0
  for audio_stream in audio_streams {
    cmd += ["-map", f"0:{audio_stream.index}"]
    var source_kbps: Int? = null
    if audio_stream.bit_rate != 0 {
      source_kbps = probe.trunc_float(audio_stream.bit_rate.float() / 1000.0 + 0.5)
    }
    if source_kbps == null or (source_kbps ?? 0) == 0 {
      match probe.probe_audio_br(src, audio_ordinal(info, audio_stream), 8) {
        Ok(est) => {
          match est {
            null => {}
            value => {
              if (value ?? 0) != 0 {
                source_kbps = probe.trunc_float((value ?? 0).float() / 1000.0 + 0.5)
              }
            }
          }
        }
        Err(_) => {}
      }
    }
    var channels = audio_stream.channels
    if channels == 0 {
      channels = 2
    }
    let audio_br = probe.target_audio_bitrate(channels, source_kbps)
    audio_args += [f"-c:a:{out_idx}", "aac_at", f"-b:a:{out_idx}", audio_br]
    out_idx += 1
  }
  cmd += mp4_sub_args(subtitle_streams)
  cmd += video_args
  if !vf_filters.is_empty() {
    cmd += ["-vf", vf_filters.join(separator: ",")]
  }
  cmd += audio_args
  cmd += ["-movflags", "+faststart", "-map_metadata", "0", "-map_chapters", "0", dst.display()]
  Ok(cmd)
}

pure stream_counts(info: probe.ProbeInfo) -> List[Str] {
  var counts: List[Str] = []
  for stream_value in info.streams {
    if stream_value.codec_type == "video" and probe.is_image_video_stream(stream_value) {
      continue
    }
    counts += [stream_value.codec_type]
  }
  counts
}

pure count_kind(values: List[Str], kind: Str) -> Int {
  var n = 0
  for value in values {
    if value == kind {
      n += 1
    }
  }
  n
}

pure abs_int(value: Int) -> Int {
  if value < 0 {
    -value
  } else {
    value
  }
}

pure round_even(value: Float) -> Int {
  let truncated = probe.trunc_float(value)
  if truncated % 2 == 0 {
    truncated
  } else if truncated > 0 {
    truncated - 1
  } else {
    truncated - 1
  }
}

## Expected output video geometry.
export type GeometryT = {width: Int, height: Int}

## Expected output geometry after crop and scale.
export proc expected_geometry(task: EncodeTask, preset: PresetT) -> GeometryT? {
  match probe.first_video(task.info) {
    null => null,
    value => {
      var width = (value ?? task.info.streams[0]).width
      var height = (value ?? task.info.streams[0]).height
      match task.crop_rect {
        null => {}
        rect => {
          let r = rect ?? crop.CropRect(width: 0, height: 0, x: 0, y: 0)
          width = r.width
          height = r.height
        }
      }
      if preset.scale > 0 {
        let scale = preset.scale
        if width > height {
          var new_height = height
          if scale < new_height {
            new_height = scale
          }
          width = round_even(width.float() * new_height.float() / height.float())
          if width < 2 {
            width = 2
          }
          height = new_height
        } else {
          var new_width = width
          if scale < new_width {
            new_width = scale
          }
          height = round_even(height.float() * new_width.float() / width.float())
          if height < 2 {
            height = 2
          }
          width = new_width
        }
      }
      GeometryT(width: width, height: height)
    }
  }
}

proc expected_fps(task: EncodeTask) -> Float? {
  match probe.first_video(task.info) {
    null => null,
    value => {
      let video_stream = value ?? task.info.streams[0]
      var fps = probe.parse_fps(video_stream.avg_frame_rate)
      if fps == 0.0 {
        fps = probe.parse_fps(video_stream.r_frame_rate)
      }
      if fps == 0.0 {
        null
      } else {
        var result = fps
        let field_order = video_stream.field_order.lower()
        if field_order != "" and field_order != "progressive" and field_order != "unknown" {
          result = fps * 2.0
        }
        result
      }
    }
  }
}

proc decode_integrity_check(dst: Path) -> StructureResult {
  let argv = ["ffmpeg", "-nostdin", "-hide_banner", "-v", "error", "-xerror", "-i", dst.display(), "-f", "null", "-"]
  match quality.qrun(argv) {
    Ok(_) => StructureResult(ok: true, reason: ""),
    Err(message) => {
      let stderr_text = message
      if "null" in stderr_text and ("Unknown format" in stderr_text or "not known" in stderr_text or "Invalid argument" in stderr_text) {
        print f"Warning: ffmpeg build cannot run a decode-integrity pass (null muxer unavailable); accepting {dst.name} on the remaining checks"
        StructureResult(ok: true, reason: "")
      } else {
        StructureResult(ok: false, reason: stderr_text)
      }
    }
  }
}

type StructureResult = {ok: Bool, reason: Str}

proc validate_output_structure(task: EncodeTask, preset: PresetT, dst: Path) -> StructureResult {
  let dst_info = match probe.ffprobe(dst) {
    Ok(value) => value,
    Err(message) => {
      return StructureResult(ok: false, reason: f"could not probe encoded file: {message}")
    }
  }
  let dst_video_opt = probe.first_video(dst_info)
  match dst_video_opt {
    null => {
      return StructureResult(ok: false, reason: "encoded file must contain one video stream")
    }
    value => {}
  }
  if count_kind(stream_counts(dst_info), "video") != 1 {
    return StructureResult(ok: false, reason: "encoded file must contain one video stream")
  }
  let dst_video = dst_video_opt ?? dst_info.streams[0]
  if dst_video.codec_name.lower() != "hevc" {
    return StructureResult(ok: false, reason: f"encoded video codec is '{dst_video.codec_name}', expected 'hevc'")
  }
  match expected_geometry(task, preset) {
    null => {}
    value => {
      let geometry = value ?? GeometryT(width: 0, height: 0)
      if abs_int(dst_video.width - geometry.width) > 2 or abs_int(dst_video.height - geometry.height) > 2 {
        return StructureResult(ok: false, reason: f"encoded video geometry {dst_video.width}x{dst_video.height} does not match expected {geometry.width}x{geometry.height}")
      }
    }
  }
  match expected_fps(task) {
    null => {}
    value => {
      let expected = value ?? 0.0
      var dst_fps = probe.parse_fps(dst_video.avg_frame_rate)
      if dst_fps == 0.0 {
        dst_fps = probe.parse_fps(dst_video.r_frame_rate)
      }
      if dst_fps == 0.0 or quality.abs_float(dst_fps - expected) / expected > 0.01 {
        return StructureResult(ok: false, reason: f"encoded video cadence {dst_fps.format(precision: 3)} fps does not match expected {expected.format(precision: 3)} fps")
      }
    }
  }
  let dst_duration = dst_info.format.duration
  var duration_tolerance = 0.005 * task.duration
  if duration_tolerance < 0.5 {
    duration_tolerance = 0.5
  }
  if task.duration > 0.0 and quality.abs_float(dst_duration - task.duration) > duration_tolerance {
    return StructureResult(ok: false, reason: f"encoded timeline covers {dst_duration.format(precision: 3)}s of {task.duration.format(precision: 3)}s source (tolerance {duration_tolerance.format(precision: 3)}s)")
  }
  let dst_audio = probe.audio_streams(dst_info)
  if dst_audio.len() != task.audio_streams.len() {
    return StructureResult(ok: false, reason: f"encoded file has {dst_audio.len()} audio streams, expected {task.audio_streams.len()}")
  }
  for stream_value in dst_audio {
    if stream_value.codec_name.lower() != "aac" {
      return StructureResult(ok: false, reason: f"encoded audio codec is '{stream_value.codec_name}', expected 'aac'")
    }
  }
  if sorted_languages(dst_audio) != sorted_languages(task.audio_streams) {
    return StructureResult(ok: false, reason: "encoded audio track languages do not match the selected source tracks")
  }
  var expected_subs: List[Str] = []
  for stream_value in mp4_subtitle_streams(task.subtitle_streams) {
    let codec = stream_value.codec_name.lower()
    if codec in LOSSLESS_MOV_TEXT {
      expected_subs += ["mov_text"]
    } else {
      expected_subs += [codec]
    }
  }
  var actual_subs: List[Str] = []
  for stream_value in probe.subtitle_streams(dst_info) {
    actual_subs += [stream_value.codec_name.lower()]
  }
  if actual_subs != expected_subs {
    var actual_text = actual_subs.join(separator: ", ")
    if actual_text == "" {
      actual_text = "none"
    }
    var expected_text = expected_subs.join(separator: ", ")
    if expected_text == "" {
      expected_text = "none"
    }
    return StructureResult(ok: false, reason: f"encoded subtitle codecs {actual_text} do not match expected {expected_text}")
  }
  let decode = decode_integrity_check(dst)
  if !decode.ok {
    return StructureResult(ok: false, reason: f"encoded file failed the decode-integrity pass: {decode.reason}")
  }
  StructureResult(ok: true, reason: "")
}

pure sorted_languages(streams: List[probe.ProbeStream]) -> List[Str] {
  var languages: List[Str] = []
  for stream_value in streams {
    languages += [stream_language(stream_value).lower()]
  }
  var out: List[Str] = []
  for language in languages {
    var result: List[Str] = []
    var inserted = false
    for existing in out {
      if !inserted and language < existing {
        result += [language]
        inserted = true
      }
      result += [existing]
    }
    if !inserted {
      result += [language]
    }
    out = result
  }
  out
}

## Reason a destructive encode must refuse, or null.
export proc destructive_preflight_reason(info: probe.ProbeInfo, selection_explicit: Bool) -> Str? {
  var unsupported: List[Str] = []
  for stream_value in probe.subtitle_streams(info) {
    let codec = stream_value.codec_name.lower()
    if !(codec in LOSSLESS_MOV_TEXT or codec in SIDECAR_CODECS) and !(codec in unsupported) {
      unsupported += [codec]
    }
  }
  if !unsupported.is_empty() and !selection_explicit {
    var sorted_bad: List[Str] = []
    for bad in unsupported {
      var result: List[Str] = []
      var inserted = false
      for existing in sorted_bad {
        if !inserted and bad < existing {
          result += [bad]
          inserted = true
        }
        result += [existing]
      }
      if !inserted {
        result += [bad]
      }
      sorted_bad = result
    }
    return f"source has subtitle tracks with codecs that cannot be preserved in MP4 or supported sidecars: {sorted_bad.join(separator: ", ")}; refusing to discard them implicitly — re-run interactively to choose which tracks to keep or discard"
  }
  null
}

proc make_staging(dst: Path, tmp_root: Path?) -> Result[Path, Str] {
  match tmp_root {
    null => {
      let staging = match fs.temp_sibling(dst.parent / ".movies-encode-") {
        Ok(value) => value,
        Err(e) => {
          return Err(e.message)
        }
      }
      match staging.mkdir(parents: false) {
        Ok(_) => Ok(staging),
        Err(e) => Err(e.message),
      }
    }
    value => {
      let root = value ?? dst.parent
      let root_dev = match fs.stat(root) {
        Ok(st) => st.dev,
        Err(e) => {
          return Err(f"could not stat --tmp-dir {root.display()}: {e.message}")
        }
      }
      let parent_dev = match fs.stat(dst.parent) {
        Ok(st) => st.dev,
        Err(e) => {
          return Err(e.message)
        }
      }
      if root_dev != parent_dev {
        return Err(f"--tmp-dir {root.display()} is not on the same filesystem as the destination {dst.parent.display()}; staging must stay on the destination filesystem so publication can be atomic")
      }
      let staging = match fs.temp_sibling(root / ".movies-encode-") {
        Ok(path_value) => path_value,
        Err(e) => {
          return Err(e.message)
        }
      }
      match staging.mkdir(parents: false) {
        Ok(_) => Ok(staging),
        Err(e) => Err(e.message),
      }
    }
  }
}

proc sidecar_final_paths(task: EncodeTask) -> List[Path] {
  var out: List[Path] = []
  for stream_value in sidecar_subtitle_streams(task.subtitle_streams) {
    out += [subtitle_sidecar_path(task.dst, stream_value)]
  }
  out
}

proc task_final_paths(task: EncodeTask) -> List[Path] {
  [task.dst] + sidecar_final_paths(task)
}

proc validate_batch_manifest(tasks: List[EncodeTask]) -> Result[Unit, Str] {
  var keys: List[Str] = []
  var owners: List[List[Str]] = []
  var conflict_keys: List[Str] = []
  for task in tasks {
    for final_path in task_final_paths(task) {
      let key = verified.resolve_path(final_path).display()
      var found = -1
      var i = 0
      while i < keys.len() {
        if keys[i] == key {
          found = i
        }
        i += 1
      }
      if found >= 0 {
        owners[found] += [task.src.name]
        if !(key in conflict_keys) {
          conflict_keys += [key]
        }
      } else {
        keys += [key]
        owners += [[task.src.name]]
      }
    }
  }
  if conflict_keys.is_empty() {
    return Ok(())
  }
  var lines: List[Str] = []
  var sorted_conflicts: List[Str] = []
  for key in conflict_keys {
    var result: List[Str] = []
    var inserted = false
    for existing in sorted_conflicts {
      if !inserted and key < existing {
        result += [key]
        inserted = true
      }
      result += [existing]
    }
    if !inserted {
      result += [key]
    }
    sorted_conflicts = result
  }
  for key in sorted_conflicts {
    var names: List[Str] = []
    var i = 0
    while i < keys.len() {
      if keys[i] == key {
        names = owners[i]
      }
      i += 1
    }
    var sorted_names: List[Str] = []
    for name in names {
      var result: List[Str] = []
      var inserted = false
      for existing in sorted_names {
        if !inserted and name < existing {
          result += [name]
          inserted = true
        }
        result += [existing]
      }
      if !inserted {
        result += [name]
      }
      sorted_names = result
    }
    lines += [f"  {key}  (mapped by: {sorted_names.join(separator: ", ")})"]
  }
  Err("Conflicting output paths; refusing to start the batch:\n" + lines.join(separator: "\n"))
}

proc tail_lines(text: Str) -> List[Str] {
  let trimmed = text.trim()
  if trimmed == "" {
    return []
  }
  let all = trimmed.split("\n")
  var out: List[Str] = []
  var i = all.len() - 12
  if i < 0 {
    i = 0
  }
  while i < all.len() {
    out += [all[i]]
    i += 1
  }
  out
}

proc report_failure(display: ProgressDisplay, label: Str, src_name: Str, phase: Str, reason: Str, stderr_text: Str) -> ProgressDisplay {
  var message = f"Failed: {src_name}\n  Phase: {phase}\n  Reason: {reason}"
  if stderr_text.trim() != "" {
    message += "\n  ffmpeg stderr:"
    for line in tail_lines(stderr_text) {
      message += f"\n    {line}"
    }
  }
  if label != "" {
    pd_fail(display, label, message)
  } else {
    eprint $message
    display
  }
}

proc report_done(display: ProgressDisplay, label: Str, task: EncodeTask, staged_mp4: Path, staged_sidecars: List[Path], suffix: Str, src_size_opt: Int?) -> ProgressDisplay {
  var src_size = src_size_opt ?? 0
  if src_size_opt == null {
    match fs.stat(task.src) {
      Ok(st) => {
        src_size = st.size
      }
      Err(_) => {}
    }
  }
  var dst_size = 0
  match fs.stat(task.dst) {
    Ok(st) => {
      dst_size = st.size
    }
    Err(_) => {
      match fs.stat(staged_mp4) {
        Ok(st) => {
          dst_size = st.size
        }
        Err(_) => {}
      }
    }
  }
  var pct = 0.0
  if src_size != 0 {
    pct = (dst_size.float() - src_size.float()) / src_size.float() * 100.0
  }
  var pct_text = pct.format(precision: 1)
  if pct >= 0.0 {
    pct_text = "+" + pct_text
  }
  var done = f"Done:   {task.src.name}  {fmt_size(src_size)} -> {fmt_size(dst_size)}  ({pct_text}%)"
  if suffix != "" {
    done += f"  {suffix}"
  }
  if !staged_sidecars.is_empty() {
    var names: List[Str] = []
    for final_path in sidecar_final_paths(task) {
      names += [final_path.name]
    }
    done += f"  subtitles: {names.join(separator: ", ")}"
  }
  if label != "" {
    pd_finish(display, label, done)
  } else {
    print $done
    display
  }
}

type StagedEncode = {staging: Path, staged_mp4: Path, staged_sidecars: List[Path]}

type StageResult = {staged: StagedEncode?, display: ProgressDisplay}

type TaskOutcome = {ok: Bool, display: ProgressDisplay}

proc stage_encode(task: EncodeTask, preset: PresetT, hdr_policy: Str, mode: Str, display_in: ProgressDisplay, label: Str, tmp_root: Path?) -> StageResult {
  var display = display_in
  if mode != "plain" {
    match destructive_preflight_reason(task.info, task.selection_explicit) {
      null => {}
      value => {
        var mode_label = "delete"
        if mode != "delete" {
          mode_label = "in-place"
        }
        let reason = value ?? ""
        display = report_failure(display, label, task.src.name, f"{mode_label} safety preflight", f"{reason}; run without --{mode_label} to keep the encoded MP4 alongside the source", "")
        return StageResult(staged: null, display: display)
      }
    }
  }
  let staging = match make_staging(task.dst, tmp_root) {
    Ok(value) => value,
    Err(message) => {
      display = report_failure(display, label, task.src.name, "staging setup", message, "")
      return StageResult(staged: null, display: display)
    }
  }
  let staged_mp4 = staging / task.dst.name
  let cmd = match build_cmd(task.src, staged_mp4, preset, task.info, hdr_policy, task.audio_streams, task.subtitle_streams, task.crop_rect, mode != "plain") {
    Ok(value) => value,
    Err(message) => {
      display = report_failure(display, label, task.src.name, "post-encode validation", f"encoded file rejected; source kept: {message}", "")
      quality.remove_tree(staging)
      return StageResult(staged: null, display: display)
    }
  }
  if label != "" {
    display = pd_start(display, label)
  } else {
    print f"Output: {task.dst.name}"
  }
  let outcome = run_encode(cmd, task.duration, label, display)
  display = outcome.display
  if !outcome.ok {
    display = report_failure(display, label, task.src.name, "ffmpeg encode", "ffmpeg exited with a non-zero status", outcome.stderr)
    quality.remove_tree(staging)
    return StageResult(staged: null, display: display)
  }
  let structure = validate_output_structure(task, preset, staged_mp4)
  if !structure.ok {
    display = report_failure(display, label, task.src.name, "post-encode validation", f"encoded file failed structural validation; source kept: {structure.reason}", "")
    quality.remove_tree(staging)
    return StageResult(staged: null, display: display)
  }
  let sidecars = extract_sidecars(task.src, task.dst, task.subtitle_streams, staging)
  if !sidecars.ok {
    display = report_failure(display, label, task.src.name, "subtitle sidecar extraction", "could not extract selected DVD/VobSub subtitles; source kept", sidecars.stderr)
    quality.remove_tree(staging)
    return StageResult(staged: null, display: display)
  }
  if mode != "plain" {
    var rejection = ""
    let src_size = match fs.stat(task.src) {
      Ok(st) => st.size,
      Err(e) => {
        rejection = e.message
        0
      }
    }
    if rejection == "" {
      var total = 0
      let artifacts = [staged_mp4] + sidecars.staged
      for artifact in artifacts {
        match fs.stat(artifact) {
          Ok(st) => {
            total += st.size
          }
          Err(e) => {
            rejection = e.message
          }
        }
      }
      if rejection == "" and !quality.accepts_size(src_size, total) {
        rejection = "output does not save at least 10%"
      }
    }
    if rejection == "" {
      let source_video = probe.first_video(task.info)
      let output_info = match probe.ffprobe(staged_mp4) {
        Ok(value) => value,
        Err(message) => {
          rejection = message
          task.info
        }
      }
      if rejection == "" {
        let output_video = probe.first_video(output_info)
        match source_video {
          null => {
            rejection = "no comparable video tracks"
          }
          value => {
            match output_video {
              null => {
                rejection = "no comparable video tracks"
              }
              out_value => {
                match quality.compare_samples("ffmpeg", verified.resolve_path(task.src), value ?? task.info.streams[0], verified.resolve_path(staged_mp4), out_value ?? output_info.streams[0], task.duration, verified.resolve_path(staging)) {
                  Ok(compared) => {
                    if !quality.fidelity_qualifies(compared.fidelity) {
                      rejection = f"{compared.model.name} mean={compared.fidelity.mean.format(precision: 2)}, p5={compared.fidelity.fifth_percentile.format(precision: 2)} missed fidelity policy"
                    }
                  }
                  Err(message) => {
                    rejection = message
                  }
                }
              }
            }
          }
        }
      }
    }
    if rejection != "" {
      display = report_failure(display, label, task.src.name, "post-encode validation", f"encoded file rejected; source kept: {rejection}", "")
      quality.remove_tree(staging)
      return StageResult(staged: null, display: display)
    }
  }
  let artifacts = [staged_mp4] + sidecars.staged
  for artifact in artifacts {
    match publish.fsync_file(artifact) {
      Ok(_) => {}
      Err(e) => {
        display = report_failure(display, label, task.src.name, "sync", f"could not fsync staged output {artifact.display()}: {e.message}; source kept", "")
        quality.remove_tree(staging)
        return StageResult(staged: null, display: display)
      }
    }
  }
  StageResult(staged: StagedEncode(staging: staging, staged_mp4: staged_mp4, staged_sidecars: sidecars.staged), display: display)
}

proc publish_batch(task: EncodeTask, staged: StagedEncode) -> Result[Unit, Str] {
  var pairs: List[publish.PublishPair] = []
  var i = 0
  while i < staged.staged_sidecars.len() {
    pairs += [publish.PublishPair(staged: staged.staged_sidecars[i], output: sidecar_final_paths(task)[i])]
    i += 1
  }
  pairs += [publish.PublishPair(staged: staged.staged_mp4, output: task.dst)]
  match publish.publish_outputs(pairs) {
    Ok(_) => {
      match publish.fsync_directory(task.dst.parent) {
        Ok(_) => Ok(()),
        Err(e) => Err(e.message),
      }
    }
    Err(message) => Err(message),
  }
}

proc source_identity_changed(task: EncodeTask) -> Bool {
  match task.src_identity {
    null => false,
    value => {
      match publish.source_identity(task.src) {
        Ok(current) => current != (value ?? publish.SourceIdentity(dev: 0, ino: 0, mtime_ns: 0, size: 0)),
        Err(_) => true,
      }
    }
  }
}

proc encode_task_plain(task: EncodeTask, preset: PresetT, hdr_policy: Str, display_in: ProgressDisplay, label: Str) -> TaskOutcome {
  let staged_result = stage_encode(task, preset, hdr_policy, "plain", display_in, label, null)
  var display = staged_result.display
  match staged_result.staged {
    null => TaskOutcome(ok: false, display: display),
    value => {
      let staged = value ?? StagedEncode(staging: task.dst.parent, staged_mp4: task.dst, staged_sidecars: [])
      match publish_batch(task, staged) {
        Ok(_) => {
          quality.remove_tree(staged.staging)
          display = report_done(display, label, task, staged.staged_mp4, staged.staged_sidecars, "", null)
          TaskOutcome(ok: true, display: display)
        }
        Err(message) => {
          display = report_failure(display, label, task.src.name, "output publication", f"could not publish encoded output: {message}", "")
          quality.remove_tree(staged.staging)
          TaskOutcome(ok: false, display: display)
        }
      }
    }
  }
}

proc encode_task_delete(task: EncodeTask, preset: PresetT, hdr_policy: Str, display_in: ProgressDisplay, label: Str, tmp_root: Path?) -> TaskOutcome {
  let staged_result = stage_encode(task, preset, hdr_policy, "delete", display_in, label, tmp_root)
  var display = staged_result.display
  match staged_result.staged {
    null => {
      return TaskOutcome(ok: false, display: display)
    }
    value => {}
  }
  let staged = staged_result.staged ?? StagedEncode(staging: task.dst.parent, staged_mp4: task.dst, staged_sidecars: [])
  match publish_batch(task, staged) {
    Ok(_) => {}
    Err(message) => {
      display = report_failure(display, label, task.src.name, "output publication", f"could not publish encoded output; source kept: {message}", "")
      quality.remove_tree(staged.staging)
      return TaskOutcome(ok: false, display: display)
    }
  }
  var src_size_opt: Int? = null
  match fs.stat(task.src) {
    Ok(st) => {
      src_size_opt = st.size
    }
    Err(_) => {}
  }
  let quarantine = match fs.temp_sibling(task.src) {
    Ok(value) => value,
    Err(e) => {
      display = report_failure(display, label, task.src.name, "source deletion", f"outputs published but the source could not be moved aside for verification: {e.message}; source kept at {task.src.display()}", "")
      quality.remove_tree(staged.staging)
      return TaskOutcome(ok: false, display: display)
    }
  }
  match task.src.rename(to: quarantine, overwrite: true) {
    Ok(_) => {}
    Err(e) => {
      display = report_failure(display, label, task.src.name, "source deletion", f"outputs published but the source could not be moved aside for verification: {e.message}; source kept at {task.src.display()}", "")
      quality.remove_tree(staged.staging)
      return TaskOutcome(ok: false, display: display)
    }
  }
  var verification = ""
  match task.src_identity {
    null => {
      verification = "the source identity could not be captured before encoding"
    }
    value => {
      match publish.source_identity(quarantine) {
        Ok(current) => {
          if current != (value ?? publish.SourceIdentity(dev: 0, ino: 0, mtime_ns: 0, size: 0)) {
            verification = "the source changed while encoding"
          }
        }
        Err(e) => {
          verification = f"the quarantined source could not be stat'ed: {e.message}"
        }
      }
    }
  }
  if verification != "" {
    match fs.link(quarantine, task.src) {
      Ok(_) => {
        let _ = quarantine.remove()
        display = report_failure(display, label, task.src.name, "source deletion", f"outputs published but {verification}; source kept in place", "")
        quality.remove_tree(staged.staging)
        return TaskOutcome(ok: false, display: display)
      }
      Err(e) => {
        display = report_failure(display, label, task.src.name, "source deletion", f"outputs published but {verification} and the original could not be put back: {e.message}; original preserved at {quarantine.display()}", "")
        quality.remove_tree(staged.staging)
        return TaskOutcome(ok: false, display: display)
      }
    }
  }
  match quarantine.remove() {
    Ok(_) => {}
    Err(e) => {
      display = report_failure(display, label, task.src.name, "source deletion", f"outputs published but the original could not be removed: {e.message}; original preserved at {quarantine.display()}", "")
      quality.remove_tree(staged.staging)
      return TaskOutcome(ok: false, display: display)
    }
  }
  let _ = publish.fsync_directory(task.src.parent)
  quality.remove_tree(staged.staging)
  display = report_done(display, label, task, staged.staged_mp4, staged.staged_sidecars, "deleted source", src_size_opt)
  TaskOutcome(ok: true, display: display)
}

proc encode_task_in_place(task: EncodeTask, preset: PresetT, hdr_policy: Str, display_in: ProgressDisplay, label: Str, tmp_root: Path?) -> TaskOutcome {
  let staged_result = stage_encode(task, preset, hdr_policy, "in_place", display_in, label, tmp_root)
  var display = staged_result.display
  match staged_result.staged {
    null => {
      return TaskOutcome(ok: false, display: display)
    }
    value => {}
  }
  let staged = staged_result.staged ?? StagedEncode(staging: task.dst.parent, staged_mp4: task.dst, staged_sidecars: [])
  var published_sidecars: List[publish.PublishedOutput] = []
  if !staged.staged_sidecars.is_empty() {
    var pairs: List[publish.PublishPair] = []
    var i = 0
    while i < staged.staged_sidecars.len() {
      pairs += [publish.PublishPair(staged: staged.staged_sidecars[i], output: sidecar_final_paths(task)[i])]
      i += 1
    }
    match publish.publish_outputs_tracked(pairs) {
      Ok(value) => {
        published_sidecars = value
        let _ = publish.fsync_directory(task.dst.parent)
      }
      Err(message) => {
        display = report_failure(display, label, task.src.name, "output publication", f"could not publish subtitle sidecars; source kept: {message}", "")
        quality.remove_tree(staged.staging)
        return TaskOutcome(ok: false, display: display)
      }
    }
  }
  if source_identity_changed(task) {
    for published in published_sidecars {
      let _ = publish.remove_if_same_identity(published.output, published.identity)
    }
    display = report_failure(display, label, task.src.name, "source replacement", f"source changed while encoding; refusing to replace it. Encoded file kept at {staged.staged_mp4.display()}", "")
    return TaskOutcome(ok: false, display: display)
  }
  var src_size_opt: Int? = null
  match task.src_identity {
    null => {}
    value => {
      src_size_opt = (value ?? publish.SourceIdentity(dev: 0, ino: 0, mtime_ns: 0, size: 0)).size
    }
  }
  match publish.atomic_replace(staged.staged_mp4, task.dst, task.src_identity) {
    Ok(_) => {}
    Err(message) => {
      for published in published_sidecars {
        let _ = publish.remove_if_same_identity(published.output, published.identity)
      }
      display = report_failure(display, label, task.src.name, "final move", f"could not atomically replace {task.dst.display()}: {message}; source kept. Encoded file kept at {staged.staged_mp4.display()}", "")
      return TaskOutcome(ok: false, display: display)
    }
  }
  let _ = publish.fsync_directory(task.src.parent)
  quality.remove_tree(staged.staging)
  display = report_done(display, label, task, staged.staged_mp4, staged.staged_sidecars, "replaced in place", src_size_opt)
  TaskOutcome(ok: true, display: display)
}

proc encode_task_dispatch(task: EncodeTask, preset: PresetT, hdr_policy: Str, display: ProgressDisplay, label: Str, delete_source: Bool, in_place: Bool, tmp_root: Path?) -> TaskOutcome {
  if delete_source {
    encode_task_delete(task, preset, hdr_policy, display, label, tmp_root)
  } else if in_place {
    encode_task_in_place(task, preset, hdr_policy, display, label, tmp_root)
  } else {
    encode_task_plain(task, preset, hdr_policy, display, label)
  }
}

## Prepares one encode task, or null when skipped.
export proc prepare_task(preset_name: Str, src: Path, hdr_policy: Str, assume_yes: Bool, no_crop: Bool, in_place: Bool, delete_source: Bool) -> EncodeTask? {
  if !(src.is_file() ?? false) {
    eprint f"Skipping non-file: {src.display()}"
    return null
  }
  if "-encoded-" in verified.stem_of(src.name) {
    print f"Skipping already-encoded file: {src.name}"
    return null
  }
  var preset = preset_for(preset_name) ?? preset_or_empty("")
  let destructive = in_place or delete_source
  var dst = src.parent / f"{verified.stem_of(src.name)}-encoded-{preset_name}.mp4"
  if in_place {
    if verified.suffix_of(src.name) != ".mp4" {
      eprint f"Skipping non-mp4 source for --in-place: {src.name}"
      return null
    }
    dst = src
  } else {
    if publish.lexists(dst) {
      print f"Output already exists, skipping: {dst.name}"
      return null
    }
  }
  print f"Source: {src.name}"
  let probed = match probe.ffprobe(src) {
    Ok(value) => value,
    Err(message) => {
      eprint f"Error probing {src.name}: {message}"
      return null
    }
  }
  let info = match probe.with_estimated_bitrates(src, probed) {
    Ok(value) => value,
    Err(_) => probed,
  }
  let duration = info.format.duration
  let video_opt = probe.first_video(info)
  match video_opt {
    null => {}
    value => {
      let video_stream = value ?? info.streams[0]
      if is_hdr_value(video_stream) and hdr_policy == "abort" {
        print f"Skipping HDR source: {src.name}  (use --hdr-policy retag or --hdr-policy tonemap)"
        return null
      }
    }
  }
  if !check_source_quality(src, info, assume_yes) {
    return null
  }
  var crop_rect: crop.CropRect? = null
  match video_opt {
    null => {}
    value => {
      if !no_crop {
        let video_stream = value ?? info.streams[0]
        crop_rect = crop.detect_crop(src, duration, video_stream.width, video_stream.height, 12, 3)
        match crop_rect {
          null => {}
          rect => {
            let r = rect ?? crop.CropRect(width: 0, height: 0, x: 0, y: 0)
            print f"  Crop: {r.width}x{r.height}+{r.x}+{r.y}"
          }
        }
      }
    }
  }
  let selection = select_tracks(info, destructive)
  var identity: publish.SourceIdentity? = null
  match publish.source_identity(src) {
    Ok(value) => {
      identity = value
    }
    Err(e) => {
      if destructive {
        eprint f"Skipping {src.name}: cannot stat the source ({e.message}); a destructive encode cannot verify it afterwards"
        return null
      }
    }
  }
  EncodeTask(
    src: src,
    dst: dst,
    info: info,
    duration: duration,
    audio_streams: selection.audio,
    subtitle_streams: selection.subtitles,
    crop_rect: crop_rect,
    src_identity: identity,
    selection_explicit: is_interactive(),
  )
}

## Arguments for the legacy encode command.
export type EncodeArgs = {
  preset: Str,
  paths: List[Path],
  hdr_policy: Str,
  assume_yes: Bool,
  no_crop: Bool,
  delete_source: Bool,
  in_place: Bool,
  tmp_dir: Path?,
  progress_mode: Str,
}

proc live_progress_enabled(mode: Str) -> Bool {
  if mode == "live" {
    return true
  }
  if mode == "plain" {
    return false
  }
  unix.isatty()
}

## Runs the legacy encode batch. Err is a fatal message for exit 1.
export proc run_from_args(args: EncodeArgs) -> Result[Int, Str] {
  if args.delete_source and args.in_place {
    return Err("usage:--delete cannot be combined with --in-place")
  }
  if args.delete_source and args.assume_yes {
    return Err("usage:--delete cannot be combined with --yes")
  }
  if args.in_place and args.assume_yes {
    return Err("usage:--in-place cannot be combined with --yes")
  }
  match args.tmp_dir {
    null => {}
    value => {
      if !(args.delete_source or args.in_place) {
        return Err("usage:--tmp-dir requires --delete or --in-place")
      }
      let tmp_path = value ?? p""
      if !(tmp_path.is_dir() ?? false) {
        return Err(f"usage:--tmp-dir is not a directory: {tmp_path.display()}")
      }
    }
  }
  let preset = preset_for(args.preset) ?? preset_or_empty("")
  let sources = verified.collect_sources(args.paths)
  if sources.is_empty() {
    return Err("No input files found.")
  }
  print f"Preset: {args.preset} — {preset.desc}"
  var tasks: List[EncodeTask] = []
  for src in sources {
    match prepare_task(args.preset, src, args.hdr_policy, args.assume_yes, args.no_crop, args.in_place, args.delete_source) {
      null => {}
      value => {
        tasks += [value ?? tasks[0]]
      }
    }
  }
  match validate_batch_manifest(tasks) {
    Ok(_) => {}
    Err(message) => {
      return Err(f"usage:{message}")
    }
  }
  if tasks.is_empty() {
    print "No files to encode."
    return Ok(0)
  }
  if tasks.len() == 1 {
    print "Queue: 1 file"
  } else {
    print f"Queue: {tasks.len()} files"
  }
  var display = pd_new(live_progress_enabled(args.progress_mode))
  var ok = true
  var display_after = display
  for task in tasks {
    let outcome = encode_task_dispatch(task, preset, args.hdr_policy, display_after, task.src.name, args.delete_source, args.in_place, args.tmp_dir)
    display_after = outcome.display
    ok = outcome.ok and ok
  }
  display_after = pd_close(display_after)
  if ok {
    Ok(0)
  } else {
    Err("One or more encodes failed.")
  }
}
