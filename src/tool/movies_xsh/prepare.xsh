##! Prepare movies for Apple playback: merge matching SRT sidecars,
##! shrink video under measured fidelity gates, or copy it unchanged.

use merge
use probe
use publish
use quality
use verified

const PREPARED_TAG: Str = "toolbox_prepared"
const SAMPLE_SECONDS: Float = 2.0
const PREDICTION_SLACK: Float = 1.5

## A subtitle input: sidecar file or embedded track.
export type Subtitle = {path: Path, index: Int, language: Str, disposition: Str, styled: Bool, charset: Str}

## An HEVC encoder candidate set with fidelity gates.
export type EncoderT = {codec: Str, settings: List[Int], minimum_mean: Float, minimum_fifth: Float}

## VideoToolbox encoder settings smallest-first.
export const VIDEOTOOLBOX_SETTINGS: List[Int] = [46, 48, 52, 54, 56, 58, 62, 69, 76]
## libx265 encoder settings smallest-first.
export const X265_SETTINGS: List[Int] = [26, 24, 22, 20, 18]

## The VideoToolbox prepare encoder.
export pure videotoolbox_encoder() -> EncoderT {
  EncoderT(codec: "hevc_videotoolbox", settings: VIDEOTOOLBOX_SETTINGS, minimum_mean: 90.0, minimum_fifth: 85.0)
}

## The libx265 prepare encoder.
export pure x265_encoder() -> EncoderT {
  EncoderT(codec: "libx265", settings: X265_SETTINGS, minimum_mean: 95.0, minimum_fifth: 90.0)
}

pure encoder_accepts(encoder: EncoderT, fidelity: quality.Fidelity) -> Bool {
  quality.fidelity_meets(fidelity, encoder.minimum_mean, encoder.minimum_fifth)
}

proc videotoolbox_args(video_stream: probe.ProbeStream, setting: Int) -> List[Str] {
  var strip: List[Str] = []
  if video_stream.color_transfer == "arib-std-b67" {
    strip = ["-bsf:v", "dovi_rpu=strip=1"]
  }
  quality.VIDEO_ENCODER + ["-q:v", f"{setting}"] + quality.color_args(video_stream) + strip
}

proc x265_args(video_stream: probe.ProbeStream, setting: Int) -> List[Str] {
  ["-c:v", "libx265", "-preset", "medium", "-crf", f"{setting}", "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1", "-x265-params", "log-level=error"] + quality.color_args(video_stream)
}

proc encoder_args(encoder: EncoderT, video_stream: probe.ProbeStream, setting: Int) -> List[Str] {
  if encoder.codec == "libx265" {
    x265_args(video_stream, setting)
  } else {
    videotoolbox_args(video_stream, setting)
  }
}

proc listing_names(executable: Str, option: Str) -> List[Str] {
  var names: List[Str] = []
  match quality.qrun([executable, "-hide_banner", option]) {
    Ok(output) => {
      for line in output.split("\n") {
        let fields = line.split(" ")
        var parts: List[Str] = []
        for field in fields {
          if field.trim() != "" {
            parts += [field.trim()]
          }
        }
        if parts.len() > 1 {
          names += [parts[1]]
        }
      }
    }
    Err(_) => {}
  }
  names
}

## Selects an ffmpeg with the filters and encoders prepare requires.
export proc select_ffmpeg(codec: Str) -> Result[Str, Str] {
  var directories: List[Path] = []
  let which_argv = ["which", "ffmpeg"]
  match try run.capture --text @which_argv {
    Ok(captured) => {
      if (captured.status.exit_code() ?? 1) == 0 {
        directories += [Path(captured.stdout.trim()).parent]
      }
    }
    Err(_) => {}
  }
  for prefix in ["/opt/homebrew", "/usr/local"] {
    for formula in ["ffmpeg", "ffmpeg-full"] {
      directories += [Path(prefix) / "opt" / formula / "bin"]
    }
  }
  for directory in directories {
    let executable = directory / "ffmpeg"
    let ffprobe_path = directory / "ffprobe"
    if !(executable.is_file() ?? false) or !(ffprobe_path.is_file() ?? false) {
      continue
    }
    let filters = listing_names(executable.display(), "-filters")
    let encoders = listing_names(executable.display(), "-encoders")
    if "libvmaf" in filters and "showinfo" in filters and "bwdif" in filters and codec in encoders and "aac_at" in encoders and "mov_text" in encoders {
      return Ok(executable.display())
    }
  }
  Err(f"prepare needs FFmpeg with libvmaf, {codec} and aac_at: brew install ffmpeg")
}

## ISO language of a matching SRT for a video stem, or null if unrelated.
export pure srt_language(video_stem: Str, srt_stem: Str) -> Str? {
  if srt_stem == video_stem {
    return "und"
  }
  if !srt_stem.starts_with(f"{video_stem}.") {
    return null
  }
  var found = "und"
  for part in srt_stem[video_stem.byte_len() + 1..].lower().split(".") {
    var code = merge.lang_code(part) ?? ""
    if code == "" {
      let head = part.split("-")[0]
      code = merge.lang_code(head) ?? ""
    }
    let is_flag = part == "forced" or part == "sdh" or part == "cc"
    if code == "" and !is_flag {
      return null
    }
    if code != "" {
      found = code
    }
  }
  found
}

proc sort_subtitle_paths(paths: List[Path]) -> List[Path] {
  var out: List[Path] = []
  for path in paths {
    var result: List[Path] = []
    var inserted = false
    for existing in out {
      if !inserted and path.display() < existing.display() {
        result += [path]
        inserted = true
      }
      result += [existing]
    }
    if !inserted {
      result += [path]
    }
    out = result
  }
  out
}

## Sidecar SRT subtitles matching a video file.
export proc sidecar_subtitles(video: Path) -> Result[List[Subtitle], Str] {
  var candidates: List[Path] = []
  for entry in quality.list_children(video.parent) {
    if entry.kind == "file" and verified.suffix_of(entry.name) == ".srt" {
      candidates += [entry.path]
    }
  }
  var subtitles: List[Subtitle] = []
  for srt in sort_subtitle_paths(candidates) {
    match srt_language(verified.stem_of(video.name), verified.stem_of(srt.name)) {
      null => {}
      code => {
        let language_code = code ?? ""
        var flags = "0"
        if subtitles.is_empty() {
          flags = "default"
        }
        let charset = match merge.detect_srt_encoding(srt) {
          Ok(value) => value ?? "",
          Err(e) => {
            return Err(e.message)
          }
        }
        subtitles += [Subtitle(path: srt, index: 0, language: language_code, disposition: flags, styled: false, charset: charset)]
      }
    }
  }
  Ok(subtitles)
}

## Embedded text subtitle tracks as prepare inputs.
export pure embedded_subtitles(movie: verified.MovieT, sidecars_present: Bool) -> List[Subtitle] {
  var subtitles: List[Subtitle] = []
  for track in probe.subtitle_streams(movie.info) {
    if track.codec_name in probe.TEXT_SUB_CODECS {
      var flags: List[Str] = []
      for flag in verified.disposition(track).split("+") {
        if !(sidecars_present and flag == "default") {
          flags += [flag]
        }
      }
      var joined = flags.join(separator: "+")
      if joined == "" {
        joined = "0"
      }
      let styled = track.codec_name == "ass" or track.codec_name == "ssa"
      subtitles += [Subtitle(path: movie.path, index: track.index, language: verified.language(track), disposition: joined, styled: styled, charset: "")]
    }
  }
  subtitles
}

## Tracks preserved as an external sidecar.
export pure sidecar_tracks(movie: verified.MovieT) -> List[probe.ProbeStream] {
  var tracks: List[probe.ProbeStream] = []
  var has_styled = false
  for track in probe.subtitle_streams(movie.info) {
    let styled = track.codec_name == "ass" or track.codec_name == "ssa"
    let text_unstyled = track.codec_name in probe.TEXT_SUB_CODECS and !styled
    if !text_unstyled {
      tracks += [track]
      if styled {
        has_styled = true
      }
    }
  }
  if has_styled {
    for track in movie.info.streams {
      if track.codec_type == "attachment" {
        tracks += [track]
      }
    }
  }
  tracks
}

## Whether a video is playable by AVFoundation as-is.
export pure playable(video_stream: probe.ProbeStream) -> Bool {
  if video_stream.codec_name == "h264" {
    video_stream.pix_fmt == "yuv420p" or video_stream.pix_fmt == "yuvj420p"
  } else if video_stream.codec_name == "hevc" {
    video_stream.pix_fmt == "yuv420p" or video_stream.pix_fmt == "yuv420p10le"
  } else {
    false
  }
}

## Whether a movie is already an Apple-ready MP4.
export pure ready(movie: verified.MovieT) -> Bool {
  var format_names = ""
  match probe.map_get(movie.info.format.raw, "format_name") {
    value => {
      format_names = probe.to_str(value)
    }
  }
  if !("mp4" in format_names.split(",")) {
    return false
  }
  if !playable(movie.video) {
    return false
  }
  if movie.video.codec_name == "hevc" and verified.stream_field(movie.video, "codec_tag_string") != "hvc1" {
    return false
  }
  for track in probe.audio_streams(movie.info) {
    if !verified.copy_audio(track) {
      return false
    }
  }
  for track in probe.subtitle_streams(movie.info) {
    if track.codec_name != "mov_text" {
      return false
    }
  }
  true
}

## One media packet's presentation time and size.
export type Packet = {pts: Float, size: Int}

## Packet timestamps and sizes of one stream.
export proc packets(ffmpeg: Str, path: Path, index: Int) -> Result[List[Packet], Str] {
  let text = match quality.qrun([quality.ffprobe_sibling_path(ffmpeg), "-v", "error", "-select_streams", f"{index}", "-show_entries", "packet=pts_time,size", "-of", "json", path.display()]) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let doc = match json.decode(text) {
    Ok(raw) => raw.require(Map[Str, Any]) ?? {},
    Err(e) => {
      return Err(e.message)
    }
  }
  var out: List[Packet] = []
  let rows = (probe.map_get(doc, "packets")).require(List[Any]) ?? []
  for row in rows {
    let packet = row.require(Map[Str, Any]) ?? {}
    out += [Packet(pts: probe.to_float(probe.map_get(packet, "pts_time")), size: probe.to_int(probe.map_get(packet, "size")))]
  }
  Ok(out)
}

## Muxes one prepared output with the given video arguments.
export proc mux_output(ffmpeg: Str, movie: verified.MovieT, subtitles: List[Subtitle], video_args: List[Str], output: Path) -> Result[Unit, Str] {
  var command: List[Str] = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y", "-noautorotate", "-i", movie.path.display()]
  var inputs: List[Path] = [movie.path]
  for subtitle in subtitles {
    if !(subtitle.path in inputs) {
      inputs += [subtitle.path]
      if subtitle.charset != "" {
        command += ["-sub_charenc", subtitle.charset]
      }
      command += ["-i", subtitle.path.display()]
    }
  }
  command += ["-map", f"0:{movie.video.index}"]
  command += video_args
  var audio_ordinal = 0
  for track in probe.audio_streams(movie.info) {
    command += ["-map", f"0:{track.index}", f"-c:a:{audio_ordinal}"]
    if verified.copy_audio(track) {
      command += ["copy"]
    } else {
      command += ["aac_at", f"-b:a:{audio_ordinal}", probe.target_audio_bitrate(track.channels, track.bit_rate / 1000)]
    }
    command += [f"-disposition:a:{audio_ordinal}", verified.disposition(track)]
    audio_ordinal += 1
  }
  var sub_ordinal = 0
  for subtitle in subtitles {
    var input_index = 0
    var search = 0
    while search < inputs.len() {
      if inputs[search] == subtitle.path {
        input_index = search
      }
      search += 1
    }
    command += ["-map", f"{input_index}:{subtitle.index}", f"-c:s:{sub_ordinal}", "mov_text", f"-metadata:s:s:{sub_ordinal}", f"language={subtitle.language}", f"-disposition:s:{sub_ordinal}", subtitle.disposition]
    sub_ordinal += 1
  }
  command += ["-map_metadata", "0", "-map_chapters", "0", "-metadata", f"{PREPARED_TAG}=1", "-video_track_timescale", "90000", "-movflags", "+faststart+use_metadata_tags", output.display()]
  match quality.qrun(command) {
    Ok(_) => Ok(()),
    Err(message) => Err(message),
  }
}

proc sorted_starts(packets_list: List[Packet], min_size: Int) -> List[Float] {
  var starts: List[Float] = []
  for packet in packets_list {
    if packet.size > min_size {
      starts += [packet.pts]
    }
  }
  quality.sort_floats(starts)
}

## Validates subtitle cues survived muxing unchanged.
export proc validate_subtitles(ffmpeg: Str, subtitles: List[Subtitle], output: verified.MovieT) -> Result[Unit, Str] {
  let tracks = probe.subtitle_streams(output.info)
  if tracks.len() != subtitles.len() {
    return Err("output subtitle tracks do not match the inputs")
  }
  var i = 0
  while i < tracks.len() {
    if tracks[i].codec_name != "mov_text" or verified.language(tracks[i]) != subtitles[i].language {
      return Err("output subtitle tracks do not match the inputs")
    }
    i += 1
  }
  var j = 0
  while j < subtitles.len() {
    let subtitle = subtitles[j]
    let expected_packets = match packets(ffmpeg, subtitle.path, subtitle.index) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    let actual_packets = match packets(ffmpeg, output.path, tracks[j].index) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    let expected = sorted_starts(expected_packets, 0)
    let actual = sorted_starts(actual_packets, 2)
    if actual.is_empty() {
      return Err(f"no subtitle cues from {subtitle.path.name}")
    }
    if !subtitle.styled {
      if expected.len() != actual.len() {
        return Err(f"output changed subtitle cue timing from {subtitle.path.name}")
      }
      var k = 0
      while k < expected.len() {
        if quality.abs_float(expected[k] - actual[k]) > 0.01 {
          return Err(f"output changed subtitle cue timing from {subtitle.path.name}")
        }
        k += 1
      }
    }
    j += 1
  }
  Ok(())
}

proc encode_smaller(ffmpeg: Str, movie: verified.MovieT, subtitles: List[Subtitle], encoder: EncoderT, directory: Path, output: Path, limit: Int) -> Result[Bool, Str] {
  let video_stream = movie.video
  let cadence = quality.fps(video_stream)
  let model = match quality.model_select(video_stream) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let pair = match quality.scenes(movie.duration, cadence, SAMPLE_SECONDS) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let source_packets = match packets(ffmpeg, movie.path, video_stream.index) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  var packet_total = 0
  for packet in source_packets {
    packet_total += packet.size
  }
  let source_size = match fs.stat(movie.path) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  let overhead = source_size - packet_total
  var settings: List[Int] = []
  var predicted_list: List[Int] = []
  let scratch = match fs.temp_sibling(directory / "search-") {
    Ok(value) => value,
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
  var search_error = ""
  let reference_result = quality.reel(ffmpeg, movie.path, video_stream, pair.search, scratch, "search")
  match reference_result {
    Err(message) => {
      search_error = message
    }
    Ok(reference) => {
      for setting in encoder.settings {
        var candidate: quality.Candidate = quality.Candidate(quality: setting, size: 0, path: scratch)
        match quality.encode_candidate(ffmpeg, reference, scratch, setting, encoder_args(encoder, video_stream, setting)) {
          Ok(value) => {
            candidate = value
          }
          Err(message) => {
            search_error = message
            break
          }
        }
        let predicted = overhead + probe.trunc_float(candidate.size.float() * movie.duration * cadence / reference.timestamps.len().float())
        if predicted.float() > limit.float() * PREDICTION_SLACK {
          break
        }
        match quality.evaluate_candidate(ffmpeg, reference, model, candidate) {
          Ok(fidelity) => {
            if encoder_accepts(encoder, fidelity) {
              settings += [setting]
              predicted_list += [predicted]
              if settings.len() == quality.FULL_ATTEMPTS {
                break
              }
            }
          }
          Err(message) => {
            search_error = message
            break
          }
        }
      }
    }
  }
  quality.remove_tree(scratch)
  if search_error != "" {
    return Err(search_error)
  }
  var attempt = 0
  while attempt < settings.len() {
    let setting = settings[attempt]
    let predicted = predicted_list[attempt]
    print f"{movie.path.name}: encoding with {encoder.codec} at {setting}, about {(predicted.float() / 1000000000.0).format(precision: 2)} GB"
    var mux_args = encoder_args(encoder, video_stream, setting)
    mux_args += ["-vf", quality.video_filter(video_stream, "yuv420p10le"), "-fps_mode", "passthrough", "-enc_time_base:v", "demux"]
    match mux_output(ffmpeg, movie, subtitles, mux_args, output) {
      Ok(_) => {}
      Err(message) => {
        return Err(message)
      }
    }
    let output_size = match fs.stat(output) {
      Ok(st) => st.size,
      Err(e) => {
        return Err(e.message)
      }
    }
    if output_size > limit {
      return Ok(false)
    }
    let holdout_scratch = match fs.temp_sibling(directory / "holdout-") {
      Ok(value) => value,
      Err(e) => {
        return Err(e.message)
      }
    }
    match holdout_scratch.mkdir(parents: false) {
      Ok(_) => {}
      Err(e) => {
        return Err(e.message)
      }
    }
    var holdout_error = ""
    var fidelity = quality.Fidelity(mean: 0.0, fifth_percentile: 0.0)
    let reference_result2 = quality.reel(ffmpeg, movie.path, video_stream, pair.holdout, holdout_scratch, "reference")
    match reference_result2 {
      Err(message) => {
        holdout_error = message
      }
      Ok(reference) => {
        match verified.read_movie(output) {
          Err(message) => {
            holdout_error = message
          }
          Ok(output_movie) => {
            match quality.reel(ffmpeg, output, output_movie.video, pair.holdout, holdout_scratch, "distorted") {
              Err(message) => {
                holdout_error = message
              }
              Ok(distorted) => {
                match quality.score_reels(ffmpeg, distorted, reference, model, holdout_scratch) {
                  Ok(value) => {
                    fidelity = value
                  }
                  Err(message) => {
                    holdout_error = message
                  }
                }
              }
            }
          }
        }
      }
    }
    quality.remove_tree(holdout_scratch)
    if holdout_error != "" {
      return Err(holdout_error)
    }
    print f"{movie.path.name}: {encoder.codec} at {setting}, {model.name} mean={fidelity.mean.format(precision: 2)}, p5={fidelity.fifth_percentile.format(precision: 2)}"
    if encoder_accepts(encoder, fidelity) {
      return Ok(true)
    }
    attempt += 1
  }
  Ok(false)
}

proc produce(ffmpeg: Str, movie: verified.MovieT, subtitles: List[Subtitle], encoder: EncoderT, directory: Path, output: Path) -> Result[Str, Str] {
  let size = match fs.stat(movie.path) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  if !playable(movie.video) {
    let encoded = match encode_smaller(ffmpeg, movie, subtitles, encoder, directory, output, size * quality.CONVERT_GROWTH_CEILING) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    if !encoded {
      return Err(f"no HEVC encode met the fidelity gates within {quality.CONVERT_GROWTH_CEILING}× the source size")
    }
    return Ok("encoded to HEVC")
  }
  if movie.video.codec_name == "h264" {
    match encode_smaller(ffmpeg, movie, subtitles, encoder, directory, output, size * 9 / 10) {
      Ok(true) => {
        return Ok("encoded to HEVC")
      }
      Ok(false) => {}
      Err(message) => {
        eprint f"{movie.path.name}: cannot verify a smaller encode: {message}"
      }
    }
  }
  var copy_args: List[Str] = ["-c:v", "copy"]
  if movie.video.codec_name == "hevc" {
    copy_args += ["-tag:v", "hvc1"]
  }
  match mux_output(ffmpeg, movie, subtitles, copy_args, output) {
    Ok(_) => Ok("video copied unchanged"),
    Err(message) => Err(message),
  }
}

proc prepare_staged(ffmpeg: Str, movie: verified.MovieT, subtitles: List[Subtitle], encoder: EncoderT, helper_dir: Path, swift_source: Path, destination: Path, directory: Path, sidecars_present: Bool) -> Result[Str, Str] {
  let staged = directory / destination.name
  let outcome = match produce(ffmpeg, movie, subtitles, encoder, directory, staged) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let output = match verified.read_movie(staged) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if !ready(output) {
    return Err("output is not an Apple-ready MP4")
  }
  match validate_subtitles(ffmpeg, subtitles, output) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  match verified.validate_preserved(ffmpeg, movie, output, helper_dir, swift_source) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  var pairs: List[publish.PublishPair] = []
  let external = sidecar_tracks(movie)
  if !external.is_empty() {
    let sidecar = verified.replace_suffix(staged, ".mks")
    match verified.encode_sidecar(ffmpeg, movie, external, sidecar) {
      Ok(_) => {}
      Err(message) => {
        return Err(message)
      }
    }
    pairs += [publish.PublishPair(staged: sidecar, output: verified.replace_suffix(destination, ".mks"))]
  }
  pairs += [publish.PublishPair(staged: staged, output: destination)]
  Ok(outcome)
}

## Prepares one movie file.
export proc prepare_one(ffmpeg: Str, raw_path: Path, encoder: EncoderT, helper_dir: Path, swift_source: Path) -> Result[Unit, Str] {
  let path = verified.resolve_path(raw_path)
  let movie = match verified.read_movie(path) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let format_tags = (probe.map_get(movie.info.format.raw, "tags")).require(Map[Str, Any]) ?? {}
  match probe.map_get(format_tags, PREPARED_TAG) {
    null => {}
    value => {
      print f"{path.name}: already prepared"
      return Ok(())
    }
  }
  let sidecars = match sidecar_subtitles(path) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if ready(movie) and sidecars.is_empty() {
    match verified.hardware_decode(path, helper_dir, swift_source) {
      Ok(_) => {}
      Err(message) => {
        return Err(message)
      }
    }
    print f"{path.name}: already Apple-ready"
    return Ok(())
  }
  var destination_name = f"{verified.stem_of(path.name)}.mp4"
  if verified.suffix_of(path.name) == ".mp4" {
    destination_name = f"{verified.stem_of(path.name)}-prepared.mp4"
  }
  let destination = path.parent / destination_name
  if publish.lexists(destination) {
    print f"{path.name}: skipped, {destination.name} exists"
    return Ok(())
  }
  if quality.fps(movie.video) <= 0.0 or movie.duration.format() == "NaN" or movie.duration.format() == "inf" or movie.duration <= 0.0 {
    return Err("source needs a known cadence and duration")
  }
  var kept: List[Int] = [movie.video.index]
  for track in probe.audio_streams(movie.info) {
    kept += [track.index]
  }
  for track in probe.subtitle_streams(movie.info) {
    kept += [track.index]
  }
  for track in sidecar_tracks(movie) {
    kept += [track.index]
  }
  for track in movie.info.streams {
    if !(track.index in kept) and !verified.is_chapter_track(movie, track) {
      print f"{path.name}: leaving out track {track.index} ({track.codec_type}/{track.codec_name})"
    }
  }
  var subtitles = sidecars
  subtitles += embedded_subtitles(movie, !sidecars.is_empty())
  var identity_paths: List[Path] = [path]
  for sidecar in sidecars {
    identity_paths += [sidecar.path]
  }
  var identities: List[publish.SourceIdentity] = []
  for identity_path in identity_paths {
    match publish.source_identity(identity_path) {
      Ok(value) => {
        identities += [value]
      }
      Err(e) => {
        return Err(e.message)
      }
    }
  }
  var preparing = f"{path.name}: preparing"
  for sidecar in sidecars {
    preparing += f" + {sidecar.path.name}"
  }
  print $preparing
  let workspace = match fs.temp_sibling(path.parent / ".movie-") {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    }
  }
  match workspace.mkdir(parents: false) {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    }
  }
  let staged = workspace / destination.name
  let outcome_result = prepare_staged(ffmpeg, movie, subtitles, encoder, helper_dir, swift_source, destination, workspace, !sidecars.is_empty())
  var outcome = ""
  match outcome_result {
    Err(message) => {
      quality.remove_tree(workspace)
      return Err(message)
    }
    Ok(value) => {
      outcome = value
    }
  }
  var index = 0
  while index < identity_paths.len() {
    let current = match publish.source_identity(identity_paths[index]) {
      Ok(value) => value,
      Err(e) => {
        quality.remove_tree(workspace)
        return Err(e.message)
      }
    }
    if current != identities[index] {
      quality.remove_tree(workspace)
      return Err("source changed before publication")
    }
    index += 1
  }
  var pairs: List[publish.PublishPair] = []
  if !sidecar_tracks(movie).is_empty() {
    pairs += [publish.PublishPair(staged: verified.replace_suffix(staged, ".mks"), output: verified.replace_suffix(destination, ".mks"))]
  }
  pairs += [publish.PublishPair(staged: staged, output: destination)]
  for pair in pairs {
    match publish.fsync_file(pair.staged) {
      Ok(_) => {}
      Err(e) => {
        quality.remove_tree(workspace)
        return Err(e.message)
      }
    }
  }
  match publish.publish_outputs(pairs) {
    Ok(_) => {}
    Err(message) => {
      quality.remove_tree(workspace)
      return Err(message)
    }
  }
  match publish.fsync_directory(path.parent) {
    Ok(_) => {}
    Err(e) => {
      quality.remove_tree(workspace)
      return Err(e.message)
    }
  }
  quality.remove_tree(workspace)
  let after_size = match fs.stat(destination) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  print f"{path.name}: wrote {destination.name}, {outcome}, {(identities[0].size.float() / 1000000000.0).format(precision: 2)} → {(after_size.float() / 1000000000.0).format(precision: 2)} GB"
  Ok(())
}

proc make_temp_workspace(prefix: Str) -> Result[Path, Str] {
  let base = env.get("TMPDIR") ?? "/tmp"
  let workspace = match fs.temp_sibling(Path(base) / prefix) {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    }
  }
  match workspace.mkdir(parents: false) {
    Ok(_) => Ok(workspace),
    Err(e) => Err(e.message),
  }
}

## Prepares many files; Ok(1) when any file failed (already reported).
export proc prepare_paths_cmd(paths: List[Path], swift_source: Path, ffmpeg_only: Bool) -> Result[Int, Str] {
  var encoder = videotoolbox_encoder()
  if ffmpeg_only {
    encoder = x265_encoder()
  }
  let ffmpeg = match select_ffmpeg(encoder.codec) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let sources = verified.collect_sources(paths)
  if sources.is_empty() {
    return Err("no movies found")
  }
  let workspace = match make_temp_workspace("tool-movies-") {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  var failed = false
  for path in sources {
    match prepare_one(ffmpeg, path, encoder, workspace, swift_source) {
      Ok(_) => {}
      Err(message) => {
        eprint f"{path.name}: {message}"
        failed = true
      }
    }
  }
  quality.remove_tree(workspace)
  if failed {
    Ok(1)
  } else {
    Ok(0)
  }
}
