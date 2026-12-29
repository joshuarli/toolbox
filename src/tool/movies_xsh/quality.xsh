##! Measured-encode quality primitives: sampled reels, VMAF scoring,
##! candidate search, and color-tag handling.

use probe

## Encoder argv for the verified VideoToolbox encode.
export const VIDEO_ENCODER: List[Str] = ["-c:v", "hevc_videotoolbox", "-allow_sw", "0", "-profile:v", "main10", "-pix_fmt", "p010le", "-tag:v", "hvc1"]
## Extra argv speeding up optimizer encodes.
export const OPTIMIZER_SPEED: List[Str] = ["-prio_speed", "1"]
## Quality settings searched smallest-output-first by the optimizer.
export const QUALITIES: List[Int] = [48, 62, 69, 76, 82, 88, 95, 100]
## Full encodes attempted per search.
export const FULL_ATTEMPTS: Int = 2
## Maximum output/source size ratio for convert.
export const CONVERT_GROWTH_CEILING: Int = 3

## Whether output is at most 90% of source size.
export pure accepts_size(source_size: Int, output_size: Int) -> Bool {
  output_size * 10 <= source_size * 9
}

## Whether output is within the convert growth ceiling.
export pure within_growth_ceiling(source_size: Int, output_size: Int) -> Bool {
  output_size <= source_size * CONVERT_GROWTH_CEILING
}

type CaptureOutcome = {stdout: Str, stderr: Str, code: Int}

pure floor_int(value: Float) -> Int {
  let truncated = probe.trunc_float(value)
  if value < 0.0 and value != truncated.float() {
    truncated - 1
  } else {
    truncated
  }
}

pure ceil_int(value: Float) -> Int {
  let truncated = probe.trunc_float(value)
  if value > 0.0 and value != truncated.float() {
    truncated + 1
  } else {
    truncated
  }
}

## Sorts floats ascending.
export pure sort_floats(values: List[Float]) -> List[Float] {
  var out: List[Float] = []
  for value in values {
    var inserted = false
    var result: List[Float] = []
    for existing in out {
      if !inserted and value < existing {
        result += [value]
        inserted = true
      }
      result += [existing]
    }
    if !inserted {
      result += [value]
    }
    out = result
  }
  out
}

proc run_capture(argv: List[Str]) -> Result[CaptureOutcome, Str] {
  let argv2 = argv
  match try run.capture --text @argv2 {
    Ok(captured) => Ok(CaptureOutcome(stdout: captured.stdout, stderr: captured.stderr, code: captured.status.exit_code() ?? 1)),
    Err(e) => Err(e.message),
  }
}

## Runs a command, returning stdout or an error naming the command.
export proc qrun(argv: List[Str]) -> Result[Str, Str] {
  match run_capture(argv) {
    Err(message) => Err(message),
    Ok(outcome) => {
      if outcome.code != 0 {
        let detail = outcome.stderr.trim()
        var shown = f"exit {outcome.code}"
        if detail != "" {
          shown = detail
        }
        Err(f"{argv[0]}: {shown}")
      } else {
        Ok(outcome.stdout)
      }
    }
  }
}

proc qrun_to_file(argv: List[Str], out_path: Path, err_path: Path) -> Result[Str, Str] {
  let argv2 = argv
  match spawn run @argv2 > $out_path 2> $err_path {
    Ok(child) => {
      match wait child {
        Err(e) => Err(e.message),
        Ok(status) => {
          var stderr_text = ""
          match err_path.read_text() {
            Ok(text) => {
              stderr_text = text
            }
            Err(_) => {}
          }
          let code = status.exit_code() ?? 1
          if code != 0 {
            let detail = stderr_text.trim()
            var shown = f"exit {code}"
            if detail != "" {
              shown = detail
            }
            Err(f"{argv[0]}: {shown}")
          } else {
            Ok(stderr_text)
          }
        }
      }
    }
    Err(e) => Err(e.message),
  }
}

## VMAF fidelity summary over sampled frames.
export type Fidelity = {mean: Float, fifth_percentile: Float}

## Builds fidelity from per-frame scores.
export pure fidelity_from_frames(values: List[Float]) -> Result[Fidelity, Str] {
  if values.is_empty() {
    return Err("VMAF did not produce finite frame scores")
  }
  var total = 0.0
  for value in values {
    let rendered = value.format()
    if "NaN" in rendered or "inf" in rendered {
      return Err("VMAF did not produce finite frame scores")
    }
    total += value
  }
  let ordered = sort_floats(values)
  let index = ceil_int(values.len().float() * 0.05) - 1
  Ok(Fidelity(mean: total / values.len().float(), fifth_percentile: ordered[index]))
}

## Whether fidelity meets the optimizer's 95/90 gates.
export pure fidelity_qualifies(fidelity: Fidelity) -> Bool {
  fidelity_meets(fidelity, 95.0, 90.0)
}

## Whether fidelity meets the given gates.
export pure fidelity_meets(fidelity: Fidelity, mean: Float, fifth_percentile: Float) -> Bool {
  fidelity.mean >= mean and fidelity.fifth_percentile >= fifth_percentile
}

## One sampled encode candidate.
export type Candidate = {quality: Int, size: Int, path: Path}

## Frame rate of a video stream.
export pure fps(video: probe.ProbeStream) -> Float {
  let avg = probe.parse_fps(video.avg_frame_rate)
  if avg != 0.0 {
    avg
  } else {
    probe.parse_fps(video.r_frame_rate)
  }
}

## Whether a stream is interlaced by field order.
export pure deinterlace(video: probe.ProbeStream) -> Bool {
  match video.field_order {
    "tt" => true,
    "bb" => true,
    "tb" => true,
    "bt" => true,
    else => false,
  }
}

## Video filter deinterlacing if needed and formatting to the pixel format.
export pure video_filter(video: probe.ProbeStream, pixel_format: Str) -> Str {
  if deinterlace(video) {
    f"bwdif=mode=send_frame:deint=interlaced,format={pixel_format}"
  } else {
    f"format={pixel_format}"
  }
}

pure unspecified(value: Str) -> Bool {
  match value {
    "" => true,
    "unknown" => true,
    "unspecified" => true,
    "reserved" => true,
    else => false,
  }
}

## One specified color tag and its ffmpeg option.
export type ColorTag = {field: Str, flag: Str, value: Str}

## Specified color tags of a stream in ffmpeg option order.
export pure color_tags(video: probe.ProbeStream) -> List[ColorTag] {
  let fields = [ColorTag(field: "color_space", flag: "-colorspace", value: video.color_space), ColorTag(field: "color_primaries", flag: "-color_primaries", value: video.color_primaries), ColorTag(field: "color_transfer", flag: "-color_trc", value: video.color_transfer), ColorTag(field: "color_range", flag: "-color_range", value: video.color_range)]
  var out: List[ColorTag] = []
  for tag in fields {
    if !unspecified(tag.value) {
      out += [tag]
    }
  }
  out
}

## ffmpeg color option arguments for a stream's specified tags.
export pure color_args(video: probe.ProbeStream) -> List[Str] {
  var out: List[Str] = []
  for tag in color_tags(video) {
    out += [tag.flag, tag.value]
  }
  out
}

## One sampling window: start second and frame count.
export type Scene = {start: Float, frames: Int}

## Search and holdout scene windows over a movie.
export type ScenePair = {search: List[Scene], holdout: List[Scene]}

## Builds disjoint search/holdout sampling windows.
export pure scenes(duration: Float, cadence: Float, seconds: Float) -> Result[ScenePair, Str] {
  let frames = floor_int(duration * cadence + 0.001)
  if frames < 4 {
    return Err("not enough frames for disjoint quality samples")
  }
  var count = frames / 4
  if count > 8 {
    count = 8
  }
  let span = frames.float() / (count.float() * 2.0)
  var length = floor_int(cadence * seconds)
  let half_span = floor_int(span / 2.0)
  if length > half_span {
    length = half_span
  }
  if length < 1 {
    length = 1
  }
  var search: List[Scene] = []
  var holdout: List[Scene] = []
  var index = 0
  while index < count * 2 {
    let window = Scene(start: (index.float() * span + (span - length.float()) / 2.0) / cadence, frames: length)
    if index % 2 == 0 {
      search += [window]
    } else {
      holdout += [window]
    }
    index += 1
  }
  Ok(ScenePair(search: search, holdout: holdout))
}

## A VMAF model: builtin by version name or an installed model file.
export type ModelT = {name: Str, path: Path?, hdr: Bool}

type Version = {major: Int, minor: Int, patch: Int}

pure parse_uint(text: Str) -> Int? {
  if text == "" {
    return null
  }
  var value = 0
  var i = 0
  while i < text.byte_len() {
    let ch = text[i..i + 1]
    if ch < "0" or ch > "9" {
      return null
    }
    value = value * 10 + ((bytes.from_text(ch).byte_at(0) ?? 48) - 48)
    i += 1
  }
  value
}

pure version_gt(a: Version, b: Version) -> Bool {
  if a.major != b.major {
    a.major > b.major
  } else if a.minor != b.minor {
    a.minor > b.minor
  } else {
    a.patch > b.patch
  }
}

## One directory entry by name, kind, and path.
export type DirEntryQ = {name: Str, kind: Str, path: Path}

## Lists a directory's entries by name and kind.
export proc list_children(directory: Path) -> List[DirEntryQ] {
  var out: List[DirEntryQ] = []
  match fs.children(directory) {
    Err(_) => {}
    Ok(entries) => {
      for entry in entries {
        out += [DirEntryQ(name: entry.name, kind: entry.kind, path: entry.path)]
      }
    }
  }
  out
}

## Selects the VMAF model for a stream's resolution and transfer.
export proc model_select(video: probe.ProbeStream) -> Result[ModelT, Str] {
  var roots: List[Path] = []
  let which_argv = ["which", "vmaf"]
  match try run.capture --text @which_argv {
    Ok(captured) => {
      if (captured.status.exit_code() ?? 1) == 0 {
        let exe = Path(captured.stdout.trim())
        roots += [exe.parent.parent]
      }
    }
    Err(_) => {}
  }
  roots += [p"/usr/local", p"/usr"]
  let hdr = video.color_transfer == "smpte2084" or video.color_transfer == "arib-std-b67"
  let uhd = video.width >= 2560 or video.height > 1440
  let hfr = fps(video) >= 48.0
  var prefix = "vmaf_v"
  if hdr {
    prefix = "hdr_vmaf_v"
  }
  var suffix = "_3d0h"
  if uhd {
    suffix = "_1d5h_2160"
  }
  var variants: List[Str] = [""]
  if hfr {
    variants = ["_hfr", ""]
  }
  for variant in variants {
    var best_version = Version(major: -1, minor: -1, patch: -1)
    var best_path: Path? = null
    var best_name = ""
    for root in roots {
      let model_dir = root / "share" / "libvmaf" / "model"
      for entry in list_children(model_dir) {
        if entry.kind != "dir" {
          continue
        }
        let dirname = entry.name
        if !dirname.starts_with(prefix) {
          continue
        }
        if variant != "" and !dirname.ends_with(variant) {
          continue
        }
        var middle = dirname[prefix.byte_len()..]
        if variant != "" {
          middle = middle[..middle.byte_len() - variant.byte_len()]
        }
        if !middle.starts_with("1.") {
          continue
        }
        let parts = middle[2..].split(".")
        if parts.len() != 2 {
          continue
        }
        let minor = parse_uint(parts[0])
        let patch = parse_uint(parts[1])
        match minor {
          null => continue,
          value => {}
        }
        match patch {
          null => continue,
          value => {}
        }
        let version = Version(major: 1, minor: minor ?? 0, patch: patch ?? 0)
        let wanted = f"{dirname}{suffix}.json"
        for file_entry in list_children(entry.path) {
          if file_entry.name == wanted and file_entry.kind == "file" {
            if version_gt(version, best_version) {
              best_version = version
              best_path = file_entry.path
              best_name = wanted[..wanted.byte_len() - 5]
            }
          }
        }
      }
    }
    match best_path {
      null => {}
      value => {
        return Ok(ModelT(name: best_name, path: value, hdr: hdr))
      }
    }
  }
  if hdr {
    return Err("no installed HDR VMAF v1 model for this resolution; cannot verify HDR fidelity")
  }
  var builtin = "vmaf_v0.6.1"
  if uhd {
    builtin = "vmaf_4k_v0.6.1"
  }
  Ok(ModelT(name: builtin, path: null, hdr: false))
}

## A sampled raw-video reel with its presentation timestamps.
export type Reel = {path: Path, video: probe.ProbeStream, timestamps: List[Float]}

## ffmpeg input arguments reading a reel as rawvideo.
export pure reel_input_args(reel: Reel) -> List[Str] {
  var out: List[Str] = ["-f", "rawvideo", "-pixel_format", "yuv420p10le", "-video_size", f"{reel.video.width}x{reel.video.height}", "-framerate", fps(reel.video).format(precision: 8)]
  out += color_args(reel.video)
  out += ["-i", reel.path.display()]
  out
}

proc ffmpeg_base(ffmpeg: Str) -> List[Str] {
  [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y"]
}

## ffprobe path beside an ffmpeg binary.
export proc ffprobe_sibling_path(ffmpeg: Str) -> Str {
  var result = "ffprobe"
  var i = ffmpeg.byte_len() - 1
  while i >= 0 {
    if ffmpeg[i..i + 1] == "/" {
      result = f"{ffmpeg[..i + 1]}ffprobe"
      break
    }
    i -= 1
  }
  result
}

proc run_to_file_append(argv: List[Str], out_path: Path, err_path: Path) -> Result[Str, Str] {
  let argv2 = argv
  match spawn run @argv2 >> $out_path 2> $err_path {
    Ok(child) => {
      match wait child {
        Err(e) => Err(e.message),
        Ok(status) => {
          var stderr_text = ""
          match err_path.read_text() {
            Ok(text) => {
              stderr_text = text
            }
            Err(_) => {}
          }
          let code = status.exit_code() ?? 1
          if code != 0 {
            let detail = stderr_text.trim()
            var shown = f"exit {code}"
            if detail != "" {
              shown = detail
            }
            Err(f"{argv[0]}: {shown}")
          } else {
            Ok(stderr_text)
          }
        }
      }
    }
    Err(e) => Err(e.message),
  }
}

pure extract_pts_times(log: Str, count: Int) -> List[Float] {
  var out: List[Float] = []
  var index = 0
  while out.len() < count {
    let found = log[index..].find("pts_time:")
    match found {
      null => break,
      value => {
        let start = index + (value ?? 0) + "pts_time:".byte_len()
        var end = start
        while end < log.byte_len() {
          let ch = log[end..end + 1]
          if ch == " " or ch == "\t" or ch == "\r" or ch == "\n" {
            break
          }
          end += 1
        }
        out += [probe.to_float(log[start..end])]
        index = end
      }
    }
  }
  out
}

## Samples scene windows from a source into one rawvideo reel file.
export proc reel(ffmpeg: Str, source: Path, video: probe.ProbeStream, windows: List[Scene], directory: Path, name: Str) -> Result[Reel, Str] {
  let joined = directory / f"{name}.yuv"
  match joined.write_atomic("") {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    }
  }
  var timestamps: List[Float] = []
  for scene in windows {
    let err_path = directory / f"{name}-reel.log"
    var argv = ffmpeg_base(ffmpeg)
    argv += ["-loglevel", "info", "-ss", scene.start.format(precision: 6), "-noautorotate", "-i", source.display(), "-map", f"0:{video.index}", "-vf", f"{video_filter(video, "yuv420p10le")},showinfo=checksum=0", "-frames:v", f"{scene.frames}", "-fps_mode", "passthrough", "-enc_time_base", "demux", "-threads:v", "1", "-f", "rawvideo", "-"]
    let log = match run_to_file_append(argv, joined, err_path) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    let scene_times = extract_pts_times(log, scene.frames)
    if scene_times.len() != scene.frames {
      return Err(f"could not sample {scene.frames} frames at {scene.start.format(precision: 3)}s in {source.display()}")
    }
    timestamps += scene_times
  }
  Ok(Reel(path: joined, video: video, timestamps: timestamps))
}

## Removes a directory tree.
export proc remove_tree(directory: Path) -> Unit {
  for entry in list_children(directory) {
    if entry.kind == "dir" {
      remove_tree(entry.path)
      let _ = entry.path.remove_dir()
    } else {
      let _ = entry.path.remove()
    }
  }
  let _ = directory.remove_dir()
}

proc hdr_role(ffmpeg: Str, role_video: probe.ProbeStream, suffix: Str, samples: Reel, directory: Path) -> Result[List[Str], Str] {
  let hlg = role_video.color_transfer == "arib-std-b67"
  let video = samples.video
  var color_range = ""
  if video.color_range == "tv" {
    color_range = "limited"
  } else if video.color_range == "pc" {
    color_range = "full"
  }
  if color_range == "" or color_tags(video).len() < 4 {
    return Err("HDR VMAF requires explicit range, primaries, transfer and matrix tags on both inputs")
  }
  var path = samples.path
  let primaries = video.color_primaries
  let matrix = video.color_space
  if hlg {
    if primaries != "bt2020" or matrix != "bt2020nc" {
      return Err("HLG fidelity requires BT.2020 primaries and a BT.2020 non-constant matrix")
    }
    let pq_path = directory / f"{suffix}-pq.yuv"
    let transform = f"zscale=rin={color_range}:pin=2020:min=2020_ncl:tin=arib-std-b67:r={color_range}:p=2020:m=2020_ncl:t=smpte2084:npl=1000,format=yuv420p16le"
    var transform_argv = ffmpeg_base(ffmpeg)
    transform_argv += reel_input_args(samples)
    transform_argv += ["-vf", transform, "-threads:v", "1", "-fps_mode", "passthrough", "-f", "rawvideo", pq_path.display()]
    match qrun(transform_argv) {
      Ok(_) => {}
      Err(message) => {
        return Err(f"HLG fidelity requires FFmpeg with zscale for HLG-to-PQ conversion: {message}")
      }
    }
    path = pq_path
  }
  var role_name = "reference"
  if suffix == "dist" {
    role_name = "distorted"
  }
  Ok([f"--{role_name}", path.display(), f"--color_range_{suffix}", color_range, f"--color_primaries_{suffix}", primaries, f"--color_trc_{suffix}", "pq", f"--color_matrix_{suffix}", matrix])
}

proc hdr_score(ffmpeg: Str, distorted: Reel, reference: Reel, model_path: Path, directory: Path, threads: Int) -> Result[Unit, Str] {
  let ref_video = reference.video
  if (ref_video.color_transfer != "smpte2084" and ref_video.color_transfer != "arib-std-b67") or distorted.video.color_transfer != ref_video.color_transfer {
    return Err("HDR fidelity requires inputs with the same PQ or HLG transfer")
  }
  let hlg = ref_video.color_transfer == "arib-std-b67"
  var bitdepth = "10"
  if hlg {
    bitdepth = "16"
  }
  var command: List[Str] = ["vmaf", "--width", f"{ref_video.width}", "--height", f"{ref_video.height}", "--pixel_format", "420", "--bitdepth", bitdepth, "--json", "--output", (directory / "vmaf.json").display(), "--model", f"path={model_path.display()}", "--threads", f"{threads}"]
  match hdr_role(ffmpeg, reference.video, "ref", reference, directory) {
    Ok(extra) => {
      command += extra
    }
    Err(message) => {
      return Err(message)
    }
  }
  match hdr_role(ffmpeg, distorted.video, "dist", distorted, directory) {
    Ok(extra) => {
      command += extra
    }
    Err(message) => {
      return Err(message)
    }
  }
  match qrun(command) {
    Ok(_) => Ok(()),
    Err(message) => Err(message),
  }
}

## Scores distorted against reference with the model, reading frame count checks.
export proc score_reel(ffmpeg: Str, distorted: Reel, reference: Reel, model: ModelT, directory: Path, input_override: List[Str]) -> Result[Fidelity, Str] {
  var threads = cpu.count()
  if threads > 4 {
    threads = 4
  }
  if threads < 1 {
    threads = 1
  }
  match model.path {
    null => {}
    value => {
      if model.hdr {
        match value {
          null => {}
          path => {
            let model_path = path ?? directory
            match hdr_score(ffmpeg, distorted, reference, model_path, directory, threads) {
              Ok(_) => {}
              Err(message) => {
                return Err(message)
              }
            }
          }
        }
      }
    }
  }
  if !(model.hdr and model.path != null) {
    var model_option = f"version={model.name}"
    match model.path {
      null => {}
      value => {
        let model_path = value ?? directory
        match model_path.read_bytes() {
          Ok(bytes) => {
            let _ = (directory / "model.json").write(bytes)
          }
          Err(e) => {
            return Err(e.message)
          }
        }
        model_option = f"path={(directory / "model.json").display()}"
      }
    }
    let filtergraph = f"[0:v]format=yuv420p10le,settb=1/1000,setpts=N[d];[1:v]format=yuv420p10le,settb=1/1000,setpts=N[r];[d][r]libvmaf=model={model_option}:log_fmt=json:log_path={(directory / "vmaf.json").display()}:n_threads={threads}:eof_action=endall:shortest=1:repeatlast=0"
    var argv = ffmpeg_base(ffmpeg)
    if input_override.is_empty() {
      argv += reel_input_args(distorted)
    } else {
      argv += input_override
    }
    argv += reel_input_args(reference)
    argv += ["-filter_complex", filtergraph, "-f", "null", "-"]
    match qrun(argv) {
      Ok(_) => {}
      Err(message) => {
        return Err(message)
      }
    }
  }
  let json_path = directory / "vmaf.json"
  let text = match json_path.read_text() {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    }
  }
  let doc = match json.decode(text) {
    Ok(raw) => raw.require(Map[Str, Any]) ?? {},
    Err(e) => {
      return Err(e.message)
    }
  }
  let frames_raw = doc.get("frames") ?? null
  let frames = frames_raw.require(List[Any]) ?? []
  if frames.len() != reference.timestamps.len() {
    return Err(f"VMAF compared {frames.len()} frames, expected {reference.timestamps.len()}; samples do not align")
  }
  var values: List[Float] = []
  for frame in frames {
    let frame_map = frame.require(Map[Str, Any]) ?? {}
    let metrics = (frame_map.get("metrics") ?? null).require(Map[Str, Any]) ?? {}
    values += [probe.to_float(metrics.get("vmaf") ?? null)]
  }
  fidelity_from_frames(values)
}

## Encodes one sampled candidate from a reference reel.
export proc encode_candidate(ffmpeg: Str, reference: Reel, directory: Path, quality_value: Int, encoder_args: List[Str]) -> Result[Candidate, Str] {
  var args = encoder_args
  if args.is_empty() {
    args = VIDEO_ENCODER + ["-q:v", f"{quality_value}"] + color_args(reference.video) + OPTIMIZER_SPEED
  }
  let candidate = directory / f"q{quality_value}" / "candidate.mp4"
  match candidate.parent.mkdir(parents: false) {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    }
  }
  var argv = ffmpeg_base(ffmpeg)
  argv += reel_input_args(reference)
  argv += args
  argv += ["-fps_mode", "passthrough", "-video_track_timescale", "90000", candidate.display()]
  match qrun(argv) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let sizes_text = match qrun([ffprobe_sibling_path(ffmpeg), "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=size", "-of", "csv=p=0", candidate.display()]) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  var total = 0
  var count = 0
  for line in sizes_text.split("\n") {
    let trimmed = line.trim()
    if trimmed != "" {
      match parse_uint(trimmed) {
        null => {
          return Err(f"invalid packet size: {trimmed}")
        }
        value => {
          total += value ?? 0
          count += 1
        }
      }
    }
  }
  if count != reference.timestamps.len() {
    return Err("sample encoder changed the frame count")
  }
  Ok(Candidate(quality: quality_value, size: total, path: candidate))
}

## Scores one sampled candidate against its reference reel.
export proc evaluate_candidate(ffmpeg: Str, reference: Reel, model: ModelT, candidate: Candidate) -> Result[Fidelity, Str] {
  if !model.hdr {
    let distorted = Reel(path: candidate.path, video: reference.video, timestamps: reference.timestamps)
    return score_reel(ffmpeg, distorted, reference, model, candidate.path.parent, ["-i", candidate.path.display()])
  }
  let info = match probe.ffprobe(candidate.path) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let video = match probe.first_video(info) {
    null => {
      return Err("sample encoder produced no video")
    }
    value => value ?? reference.video,
  }
  let directory = candidate.path.parent
  let scratch_result = fs.temp_sibling(directory / "score-")
  let scratch = match scratch_result {
    Ok(path) => path,
    Err(e) => {
      return Err(e.message)
    }
  }
  match scratch.mkdir(parents: false) {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    }
  }
  let raw = scratch / "decoded-candidate.yuv"
  var argv = ffmpeg_base(ffmpeg)
  argv += ["-i", candidate.path.display(), "-map", "0:v:0", "-pix_fmt", "yuv420p10le", "-fps_mode", "passthrough", "-threads:v", "1", "-f", "rawvideo", raw.display()]
  var outcome: Result[Fidelity, Str] = Err("unreachable")
  match qrun(argv) {
    Err(message) => {
      outcome = Err(message)
    }
    Ok(_) => {
      let raw_size = match fs.stat(raw) {
        Ok(st) => st.size,
        Err(_) => -1,
      }
      let ref_size = match fs.stat(reference.path) {
        Ok(st) => st.size,
        Err(_) => -2,
      }
      if raw_size != ref_size {
        outcome = Err("sample encoder changed the frame count")
      } else {
        outcome = score_reel(ffmpeg, Reel(path: raw, video: video, timestamps: reference.timestamps), reference, model, scratch, [])
      }
    }
  }
  remove_tree(scratch)
  outcome
}

## Scores two reels after checking their timestamps align.
export proc score_reels(ffmpeg: Str, distorted: Reel, reference: Reel, model: ModelT, directory: Path) -> Result[Fidelity, Str] {
  if distorted.timestamps.len() != reference.timestamps.len() {
    return Err("sample presentation timestamps do not align")
  }
  var i = 0
  while i < distorted.timestamps.len() {
    if abs_float(distorted.timestamps[i] - reference.timestamps[i]) > 0.002 {
      return Err("sample presentation timestamps do not align")
    }
    i += 1
  }
  score_reel(ffmpeg, distorted, reference, model, directory, [])
}

## Result of comparing two movies on sampled frames.
export type CompareResult = {model: ModelT, frames: Int, fidelity: Fidelity}

## Absolute value of a float.
export pure abs_float(value: Float) -> Float {
  if value < 0.0 {
    -value
  } else {
    value
  }
}

## Whether two floats are close within a relative tolerance.
export pure close_rel(a: Float, b: Float, rel: Float) -> Bool {
  if a == b {
    return true
  }
  let scale = abs_float(a)
  let other = abs_float(b)
  let top = if scale > other { scale } else { other }
  abs_float(a - b) <= rel * top
}

## Compares two movies' fidelity on search plus holdout samples.
export proc compare_samples(ffmpeg: Str, source: Path, source_video: probe.ProbeStream, output: Path, output_video: probe.ProbeStream, duration: Float, directory: Path) -> Result[CompareResult, Str] {
  if source_video.width != output_video.width or source_video.height != output_video.height or !close_rel(fps(source_video), fps(output_video), 0.002) {
    return Err("cannot compare different video resolutions, cadences or color tags")
  }
  for tag in color_tags(source_video) {
    var found_value = ""
    for other in color_tags(output_video) {
      if other.field == tag.field {
        found_value = other.value
      }
    }
    if found_value != tag.value {
      return Err("cannot compare different video resolutions, cadences or color tags")
    }
  }
  let model = match model_select(source_video) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let pair = match scenes(duration, fps(source_video), 0.5) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  var windows: List[Scene] = []
  var si = 0
  var hi = 0
  while si < pair.search.len() or hi < pair.holdout.len() {
    if hi >= pair.holdout.len() or (si < pair.search.len() and pair.search[si].start <= pair.holdout[hi].start) {
      windows += [pair.search[si]]
      si += 1
    } else {
      windows += [pair.holdout[hi]]
      hi += 1
    }
  }
  let reference = match reel(ffmpeg, source, source_video, windows, directory, "reference") {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let distorted = match reel(ffmpeg, output, output_video, windows, directory, "distorted") {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let fidelity = match score_reels(ffmpeg, distorted, reference, model, directory) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  Ok(CompareResult(model: model, frames: reference.timestamps.len(), fidelity: fidelity))
}

type ScoredCandidate = {candidate: Candidate, fidelity: Fidelity}

## Searches sampled settings for the smallest qualifying candidates.
export proc search_candidates(ffmpeg: Str, reference: Reel, model: ModelT, directory: Path) -> Result[List[Int], Str] {
  var candidates: List[Candidate] = []
  for quality_value in QUALITIES {
    let candidate = match encode_candidate(ffmpeg, reference, directory, quality_value, []) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    candidates += [candidate]
  }
  var ordered: List[Candidate] = []
  for candidate in candidates {
    var result: List[Candidate] = []
    var inserted = false
    for existing in ordered {
      if !inserted and candidate.size < existing.size {
        result += [candidate]
        inserted = true
      }
      result += [existing]
    }
    if !inserted {
      result += [candidate]
    }
    ordered = result
  }
  var qualifying: List[Int] = []
  var start = 0
  while start < ordered.len() and qualifying.len() < FULL_ATTEMPTS {
    var batch_size = FULL_ATTEMPTS - qualifying.len()
    if batch_size > 2 {
      batch_size = 2
    }
    var stop = start + batch_size
    if stop > ordered.len() {
      stop = ordered.len()
    }
    while stop < ordered.len() and ordered[stop].size == ordered[stop - 1].size {
      stop += 1
    }
    var batch: List[Candidate] = []
    var i = start
    while i < stop {
      batch += [ordered[i]]
      i += 1
    }
    var scored: List[ScoredCandidate] = []
    for candidate in batch {
      let fidelity = match evaluate_candidate(ffmpeg, reference, model, candidate) {
        Ok(value) => value,
        Err(message) => {
          return Err(message)
        }
      }
      scored += [ScoredCandidate(candidate: candidate, fidelity: fidelity)]
    }
    var scored_ordered: List[ScoredCandidate] = []
    for entry in scored {
      var result: List[ScoredCandidate] = []
      var inserted = false
      for existing in scored_ordered {
        if !inserted and quality_pair_less(entry, existing) {
          result += [entry]
          inserted = true
        }
        result += [existing]
      }
      if !inserted {
        result += [entry]
      }
      scored_ordered = result
    }
    for entry in scored_ordered {
      if fidelity_qualifies(entry.fidelity) {
        qualifying += [entry.candidate.quality]
      }
    }
    start = stop
  }
  var out: List[Int] = []
  for quality_value in qualifying {
    if out.len() < FULL_ATTEMPTS {
      out += [quality_value]
    }
  }
  Ok(out)
}

pure quality_pair_less(a: ScoredCandidate, b: ScoredCandidate) -> Bool {
  if a.candidate.size != b.candidate.size {
    a.candidate.size < b.candidate.size
  } else if a.fidelity.mean != b.fidelity.mean {
    a.fidelity.mean > b.fidelity.mean
  } else {
    a.fidelity.fifth_percentile > b.fidelity.fifth_percentile
  }
}
