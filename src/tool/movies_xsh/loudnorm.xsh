##! Two-pass loudness normalization to -16 LUFS: measure integrated
##! loudness and true peak, then re-encode only the first audio stream
##! at the linear gain that lands on target under the peak ceiling.

use probe
use publish

const TARGET_I: Float = -16.0
const CEILING_TP: Float = -1.5

## The linear gain landing loudness on target under the peak ceiling.
export pure gain_db(input_i: Float, input_tp: Float) -> Float {
  let by_loudness = TARGET_I - input_i
  let by_peak = CEILING_TP - input_tp
  if by_loudness < by_peak {
    by_loudness
  } else {
    by_peak
  }
}

pure extract_json_object(text: Str) -> Str? {
  var i = 0
  while i < text.byte_len() {
    if text[i..i + 1] == "{" {
      var j = i + 1
      while j < text.byte_len() {
        let ch = text[j..j + 1]
        if ch == "}" {
          return text[i..j + 1]
        }
        if ch == "{" {
          break
        }
        j += 1
      }
      i = j
    } else {
      i += 1
    }
  }
  null
}

pure parse_measurement_float(text: Str) -> Float? {
  let lowered = text.trim().lower()
  match lowered {
    "nan" => 0.0 / 0.0,
    "+nan" => 0.0 / 0.0,
    "-nan" => 0.0 / 0.0,
    "inf" => 1.0 / 0.0,
    "+inf" => 1.0 / 0.0,
    "infinity" => 1.0 / 0.0,
    "+infinity" => 1.0 / 0.0,
    "-inf" => -1.0 / 0.0,
    "-infinity" => -1.0 / 0.0,
    else => (text.trim().parse_float() ?? null),
  }
}

pure is_finite(value: Float) -> Bool {
  value == value and value != 1.0 / 0.0 and value != -1.0 / 0.0
}

## Extracts [input_i, input_tp] from loudnorm stderr JSON, or the
## measurement error message Python would raise for the same input.
export pure measurement_values(stderr_text: Str, src_display: Str) -> Result[List[Float], Str] {
  let object_text = extract_json_object(stderr_text)
  if object_text == null {
    return Err(f"ffmpeg did not return loudness measurement JSON for {src_display}")
  }
  let decoded = json.decode(object_text)
  let doc = match decoded {
    Ok(raw) => raw.require(Map[Str, Any]) ?? {},
    Err(_) => {
      return Err(f"ffmpeg returned invalid loudness measurement JSON for {src_display}")
    },
  }
  let input_i = parse_measurement_float(probe.to_str(doc.get("input_i") ?? null))
  let input_tp = parse_measurement_float(probe.to_str(doc.get("input_tp") ?? null))
  if input_i == null or input_tp == null {
    return Err(f"ffmpeg returned invalid loudness measurement JSON for {src_display}")
  }
  if !is_finite(input_i) or !is_finite(input_tp) {
    return Err(f"ffmpeg returned non-finite loudness measurement values for {src_display}")
  }
  Ok([input_i, input_tp])
}

## Measures loudness of a source; returns [gain_db, input_i, input_tp].
export proc measure_gain(src: Path) -> Result[List[Float], Str] {
  let argv = ["ffmpeg", "-nostdin", "-i", src.display(), "-map", "0:a:0", "-af", "loudnorm=I=-16.0:TP=-1.5:LRA=11.0:print_format=json", "-f", "null", "-"]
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
      if e is Timeout {
        failure = f"ffmpeg loudness measurement timed out for {src.display()}"
      } else {
        failure = f"could not run ffmpeg to measure loudness for {src.display()}: {e.message}"
      }
    }
  }
  if failure != "" {
    return Err(failure)
  }
  if captured_code != 0 {
    let detail = captured_stderr.trim()
    var message = f"ffmpeg loudness measurement failed for {src.display()} (exit status {captured_code})"
    if detail != "" {
      message = f"{message}: {detail}"
    }
    return Err(message)
  }
  match measurement_values(captured_stderr, src.display()) {
    Ok(values) => Ok([gain_db(values[0], values[1]), values[0], values[1]]),
    Err(message) => Err(message),
  }
}

pure round_half_up(value: Float) -> Int {
  if value >= 0.0 {
    probe.trunc_float(value + 0.5)
  } else {
    -probe.trunc_float(-value + 0.5)
  }
}

## First-stream AAC encoder selected for the host running FFmpeg.
export enum AacEncoder { AudioToolbox, Native }

## Builds the pass-2 ffmpeg command for one file.
export proc build_cmd(src: Path, dst: Path, info: probe.ProbeInfo, gain: Float, codec: AacEncoder) -> Result[List[Str], Str] {
  let encoder = match codec {
    AudioToolbox => "aac_at"
    Native => "aac"
  }
  let estimated = match probe.with_estimated_bitrates(src, info) {
    Ok(value) => value,
    Err(e) => {
      return Err(e)
    },
  }
  let audios = probe.audio_streams(estimated)
  var channels = 2
  var source_kbps: Int? = null
  if !audios.is_empty() {
    channels = audios[0].channels
    if audios[0].bit_rate != 0 {
      source_kbps = round_half_up(audios[0].bit_rate.float() / 1000.0)
    }
  }
  Ok([
    "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-progress", "pipe:1",
    "-i", src.display(),
    "-map", "0", "-c", "copy",
    "-c:a:0", encoder,
    "-b:a:0", probe.target_audio_bitrate(channels, source_kbps),
    "-filter:a:0", f"volume={gain.format(precision: 2)}dB",
    "-map_metadata", "0", "-map_chapters", "0",
    dst.display(),
  ])
}

## Result of one pass-2 encode.
export type EncodeResult = {ok: Bool, stderr: Str}

pure progress_bar(pct: Float) -> Str {
  var filled = probe.trunc_float(34.0 * pct)
  if filled > 34 {
    filled = 34
  }
  if filled < 0 {
    filled = 0
  }
  var bar = ""
  var i = 0
  while i < filled {
    bar += "█"
    i += 1
  }
  var j = filled
  while j < 34 {
    bar += "░"
    j += 1
  }
  var pct_text = (pct * 100.0).format(precision: 1)
  while pct_text.byte_len() < 5 {
    pct_text = f" {pct_text}"
  }
  f"  [{bar}] {pct_text}%"
}

proc print_progress_line(line: Str, duration: Float) {
  if duration > 0.0 and line.starts_with("out_time_us=") {
    let raw_value = line.split("=")[1].trim()
    let parsed = raw_value.parse_int() ?? null
    if parsed != null {
      let value = parsed ?? 0
      var pct = value.float() / 1000000.0 / duration
      if pct > 1.0 {
        pct = 1.0
      }
      let _ = io.write_stdout(f"\r{progress_bar(pct)}")
    }
  }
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

## Runs the pass-2 encode, rendering progress from ffmpeg's pipe output.
export proc run_encode(argv: List[Str], duration: Float) -> EncodeResult {
  let command = process.command_argv(argv[0], argv)
  let spawned = process.spawn_duplex(command: command, lifetime: time.seconds(604800))
  let child = match spawned {
    Ok(value) => value,
    Err(e) => {
      return EncodeResult(ok: false, stderr: e.message)
    },
  }
  var stderr_chunks: List[Bytes] = []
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
            print_progress_line((value ?? bytes.from_text("")).decode_lossy(), duration)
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
  print ""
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
  var exit_code = 1
  var wait_failed = ""
  match wait child {
    Ok(status) => {
      exit_code = status.exit_code() ?? 1
    },
    Err(e) => {
      wait_failed = e.message
    },
  }
  if wait_failed != "" {
    return EncodeResult(ok: false, stderr: wait_failed)
  }
  var text_parts: List[Str] = []
  for chunk in stderr_chunks {
    text_parts += [chunk.decode_lossy()]
  }
  EncodeResult(ok: exit_code == 0, stderr: text_parts.join(separator: ""))
}

pure file_stem_of(path: Path) -> Str {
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

pure file_suffix_of(path: Path) -> Str {
  let name = path.name
  var dot = -1
  var i = 0
  while i < name.byte_len() {
    if name[i..i + 1] == "." {
      dot = i
    }
    i += 1
  }
  if dot < 0 {
    ""
  } else {
    name[dot..]
  }
}

pure signed_1dp(value: Float) -> Str {
  if value >= 0.0 {
    f"+{value.format(precision: 1)}"
  } else {
    value.format(precision: 1)
  }
}

## Normalizes one file's loudness; returns the exit code.
export proc normalize(src: Path) -> Result[Int, Str] {
  if !(src.is_file() ?? false) {
    return Err(f"Error: not a file: {src.display()}")
  }
  let dst = src.parent / f"{file_stem_of(src)}-loudnorm{file_suffix_of(src)}"
  if publish.lexists(dst) {
    print f"Output already exists, skipping: {dst.name}"
    return Ok(0)
  }
  print f"Source: {src.name}"
  let info = match probe.ffprobe(src) {
    Ok(value) => value,
    Err(e) => {
      return Err(f"Error: {e}")
    },
  }
  let video = probe.first_video(info)
  if video != null and !probe.avfoundation_decodable(video.codec_name) {
    return Err(f"Error: {video.codec_name} video cannot be played by AVFoundation: {src.name}")
  }
  let duration = info.format.duration
  print "  Pass 1/2  measuring loudness..."
  let measured = match measure_gain(src) {
    Ok(value) => value,
    Err(message) => {
      return Err(f"Error: {message}")
    },
  }
  let gain = measured[0]
  let input_i = measured[1]
  let input_tp = measured[2]
  print f"  Measured: {input_i.format(precision: 1)} LUFS  true peak: {input_tp.format(precision: 1)} dBTP  target: {TARGET_I.format(precision: 0)} LUFS  gain: {signed_1dp(gain)} dB"
  var delta = gain
  if delta < 0.0 {
    delta = -delta
  }
  if delta < 0.1 {
    print "  Already at target loudness — nothing to do."
    return Ok(0)
  }
  print f"  Pass 2/2  re-encoding audio → {dst.name}"
  let stage_result = fs.temp_sibling(src.parent / "stage")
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
  let staged = stage_dir / dst.name
  defer {
    let _ = staged.remove()
    let _ = stage_dir.remove_dir()
  }
  let host = match system.uname() {
    Ok(value) => value,
    Err(e) => { return Err(f"Error: {e.message}") },
  }
  let codec = match host.sysname {
    "Darwin" => AudioToolbox
    "Linux" => Native
    else => { return Err(f"unsupported loudnorm host: {host.sysname}") }
  }
  let argv = match build_cmd(src, staged, info, gain, codec) {
    Ok(value) => value,
    Err(e) => {
      return Err(f"Error: {e}")
    },
  }
  let encoded = run_encode(argv, duration)
  if !encoded.ok {
    if encoded.stderr.trim() != "" {
      eprint f"ffmpeg:\n{encoded.stderr.trim()}"
    }
    return Err("Failed.")
  }
  match publish.publish_one(staged, dst) {
    Ok(_) => {}
    Err(message) => {
      if message.starts_with("output already exists:") {
        print f"Output already exists, skipping: {dst.name}"
        return Ok(0)
      }
      return Err(f"Error: {message}")
    }
  }
  let src_size = match fs.stat(src) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(f"Error: {e.message}")
    },
  }
  let dst_size = match fs.stat(dst) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(f"Error: {e.message}")
    },
  }
  var pct = 0.0
  if src_size != 0 {
    pct = (dst_size - src_size).float() / src_size.float() * 100.0
  }
  var pct_sign = ""
  if pct >= 0.0 {
    pct_sign = "+"
  }
  print f"Done:   {fmt_size(src_size)} → {fmt_size(dst_size)}  ({pct_sign}{pct.format(precision: 1)}%)"
  Ok(0)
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
