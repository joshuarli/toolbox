##! Verified movie conversion: measured encode search with holdout
##! fidelity gates, preservation validation, and guarded publication.

use probe
use publish
use quality

## Format tag marking optimizer-produced files.
export const OPTIMIZER_TAG: Str = "toolbox_optimizer"
## Provenance record version.
export const PROVENANCE_VERSION: Int = 2
## Current optimize policy identifier.
export const OPTIMIZE_POLICY_ID: Str = "vmaf-95-90-savings-10"
## Current convert policy identifier.
export const CONVERT_POLICY_ID: Str = "vmaf-95-90-growth-2.5x"

## Reads a raw ffprobe field of a stream as text.
export pure stream_field(stream_value: probe.ProbeStream, key: Str) -> Str {
  probe.to_str(probe.map_get(stream_value.raw, key))
}

pure truthy(value: Any) -> Bool {
  match value.require(Bool) {
    Ok(flag) => flag,
    Err(_) => {
      match value.require(Int) {
        Ok(number) => number != 0,
        Err(_) => {
          let text = probe.to_str(value)
          text != "" and text != "0"
        }
      }
    }
  }
}

## Whether an audio track can be stream-copied into a delivery file.
export pure copy_audio(track: probe.ProbeStream) -> Bool {
  if track.codec_name == "ac3" or track.codec_name == "eac3" or track.codec_name == "alac" or track.codec_name == "mp3" {
    return true
  }
  if track.codec_name == "aac" {
    match track.profile {
      "LC" => true,
      "HE-AAC" => true,
      "HE-AACv2" => true,
      else => false,
    }
  } else {
    false
  }
}

## Duration of a stream in seconds, from duration or the DURATION tag.
export pure stream_duration(stream_value: probe.ProbeStream) -> Float {
  var value = stream_field(stream_value, "duration")
  if value == "" {
    value = probe.to_str(probe.map_get(stream_value.tags, "DURATION"))
  }
  if value == "" or value == "N/A" {
    return 0.0
  }
  let parts = value.split(":")
  if parts.len() == 3 {
    probe.to_float(parts[0]) * 3600.0 + probe.to_float(parts[1]) * 60.0 + probe.to_float(parts[2])
  } else {
    probe.to_float(parts[0])
  }
}

## Disposition string of a stream (flags joined, or "0").
export pure disposition(track: probe.ProbeStream) -> Str {
  var flags: List[Str] = []
  for key in track.disposition.keys() {
    if truthy(probe.map_get(track.disposition, key)) {
      flags += [key]
    }
  }
  var joined = flags.join(separator: "+")
  if joined == "" {
    joined = "0"
  }
  joined
}

## Language tag of a stream, lowercased, defaulting to "und".
export pure language(track: probe.ProbeStream) -> Str {
  match probe.map_get(track.tags, "language") {
    null => "und",
    value => {
      let text = probe.to_str(value).lower()
      if text == "" {
        "und"
      } else {
        text
      }
    }
  }
}

## A probed movie with computed duration and delivery status.
export type MovieT = {
  path: Path,
  info: probe.ProbeInfo,
  video: probe.ProbeStream,
  duration: Float,
  delivery_video: Bool,
  delivery: Bool,
}

pure has_chapters_raw(info: probe.ProbeInfo) -> Bool {
  match probe.map_get(info.raw, "chapters") {
    null => false,
    value => {
      let items = value.require(List[Any]) ?? []
      !items.is_empty()
    }
  }
}

pure is_chapter_track_info(info: probe.ProbeInfo, track: probe.ProbeStream) -> Bool {
  has_chapters_raw(info) and track.codec_type == "data" and track.codec_name == "bin_data" and stream_field(track, "codec_tag_string") == "text" and (probe.to_str(probe.map_get(track.tags, "handler_name")) == "SubtitleHandler" or probe.to_str(probe.map_get(track.tags, "handler_name")) == "ChapterHandler")
}

## Whether a track is a chapter (timed-text handler) track.
export pure is_chapter_track(movie: MovieT, track: probe.ProbeStream) -> Bool {
  is_chapter_track_info(movie.info, track)
}

## Computes delivery-video status for a probed movie.
export pure compute_delivery_video(info: probe.ProbeInfo, video: probe.ProbeStream) -> Bool {
  var format_names = ""
  match probe.map_get(info.format.raw, "format_name") {
    null => {}
    value => {
      format_names = probe.to_str(value)
    }
  }
  var major_brand = ""
  match probe.map_get(info.format.raw, "tags") {
    null => {}
    value => {
      let tags = value.require(Map[Str, Any]) ?? {}
      major_brand = probe.to_str(probe.map_get(tags, "major_brand"))
    }
  }
  "mp4" in format_names.split(",") and major_brand != "qt  " and video.codec_name == "hevc" and video.profile == "Main 10" and video.pix_fmt == "yuv420p10le" and stream_field(video, "codec_tag_string") == "hvc1" and !quality.deinterlace(video)
}

## Probes a movie file.
export proc read_movie(path: Path) -> Result[MovieT, Str] {
  let info = match probe.ffprobe(path) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let video = match probe.first_video(info) {
    null => {
      return Err("no video track")
    }
    value => value ?? info.streams[0],
  }
  var duration = stream_duration(video)
  if duration == 0.0 {
    duration = info.format.duration
  }
  let delivery_video = compute_delivery_video(info, video)
  var delivery = delivery_video
  if delivery {
    for track in info.streams {
      let allowed = track.index == video.index or track.codec_type == "audio" or track.codec_type == "subtitle" or is_chapter_track_info(info, track)
      if !allowed {
        delivery = false
      }
    }
  }
  if delivery {
    for track in probe.audio_streams(info) {
      if !copy_audio(track) {
        delivery = false
      }
    }
  }
  if delivery {
    for track in probe.subtitle_streams(info) {
      if track.codec_name != "mov_text" {
        delivery = false
      }
    }
  }
  Ok(MovieT(path: path, info: info, video: video, duration: duration, delivery_video: delivery_video, delivery: delivery))
}

## One chapter interval with its title.
export type ChapterT = {start: Float, end: Float, title: Str}

## Chapters of a movie from its raw probe document.
export pure chapters_of(movie: MovieT) -> List[ChapterT] {
  var out: List[ChapterT] = []
  let raw_list = probe.map_get(movie.info.raw, "chapters").require(List[Any]) ?? []
  for item in raw_list {
    let chapter = item.require(Map[Str, Any]) ?? {}
    let tags = (probe.map_get(chapter, "tags")).require(Map[Str, Any]) ?? {}
    out += [ChapterT(start: probe.to_float(probe.map_get(chapter, "start_time")), end: probe.to_float(probe.map_get(chapter, "end_time")), title: probe.to_str(probe.map_get(tags, "title")))]
  }
  out
}

proc model_digest(model: quality.ModelT) -> Result[Str, Str] {
  match model.path {
    null => Ok("builtin"),
    value => {
      let model_path = value ?? p""
      match model_path.read_bytes() {
        Ok(bytes) => Ok(hash.sha256(bytes).hex()[..16]),
        Err(e) => Err(e.message),
      }
    }
  }
}

## Builds the provenance marker text for an encode attempt.
export proc provenance(policy: Str, model: quality.ModelT, detail: Str) -> Result[Str, Str] {
  match model_digest(model) {
    Ok(digest) => Ok(f"v{PROVENANCE_VERSION} policy={policy} model={model.name} digest={digest} detail={detail}"),
    Err(message) => Err(message),
  }
}

## Classifies a marker: "absent", "current", or "stale".
export pure provenance_status(raw: Str, present: Bool, policy: Str) -> Str {
  if !present or raw.trim() == "" {
    return "absent"
  }
  var policy_field = ""
  for part in raw.split(" ") {
    if "=" in part {
      let kv = part.split("=")
      if kv.len() >= 2 and kv[0] == "policy" {
        policy_field = kv[1]
      }
    }
  }
  if raw.starts_with(f"v{PROVENANCE_VERSION} ") and policy_field == policy {
    "current"
  } else {
    "stale"
  }
}

## Optimizer tag text and whether it is present.
export type TagValue = {text: Str, present: Bool}

## Returns the optimizer tag of a movie: text and whether present.
export pure optimizer_tag(movie: MovieT) -> TagValue {
  let tags = probe.map_get(movie.info.format.raw, "tags").require(Map[Str, Any]) ?? {}
  match probe.map_get(tags, OPTIMIZER_TAG) {
    null => TagValue(text: "", present: false),
    value => TagValue(text: probe.to_str(value), present: true),
  }
}

proc is_darwin() -> Bool {
  match system.uname() {
    Ok(u) => u.sysname == "Darwin",
    Err(_) => false,
  }
}

## Compiles (once) and returns the hardware-decode helper binary.
export proc hardware_decoder(directory: Path, swift_source: Path) -> Result[Path, Str] {
  if !is_darwin() {
    return Err("Apple VideoToolbox requires macOS")
  }
  let helper = directory / "hardware-decode"
  if helper.is_file() ?? false {
    return Ok(helper)
  }
  match quality.qrun(["swiftc", "-swift-version", "6", "-parse-as-library", "-O", swift_source.display(), "-o", helper.display()]) {
    Ok(_) => Ok(helper),
    Err(message) => Err(message),
  }
}

## Runs the hardware decoder over a file, failing on decode errors.
export proc hardware_decode(path: Path, directory: Path, swift_source: Path) -> Result[Unit, Str] {
  match hardware_decoder(directory, swift_source) {
    Ok(helper) => {
      match quality.qrun([helper.display(), path.display()]) {
        Ok(_) => Ok(()),
        Err(message) => Err(message),
      }
    },
    Err(message) => Err(message),
  }
}

## Display side-data entries of a video stream, preserved verbatim.
export pure display_metadata(video_stream: probe.ProbeStream) -> List[Any] {
  var out: List[Any] = []
  let items = (probe.map_get(video_stream.raw, "side_data_list")).require(List[Any]) ?? []
  for item in items {
    let entry = item.require(Map[Str, Any]) ?? {}
    let kind = probe.to_str(probe.map_get(entry, "side_data_type"))
    if kind == "Display Matrix" or kind == "Stereo 3D" or kind == "Spherical Mapping" or kind == "ICC profile" {
      out += [item]
    }
  }
  out
}

proc color_metadata(ffmpeg: Str, movie: MovieT) -> Result[List[Any], Str] {
  if movie.video.color_transfer != "smpte2084" and movie.video.color_transfer != "arib-std-b67" {
    return Ok([])
  }
  var denom = quality.fps(movie.video)
  if denom < 1.0 {
    denom = 1.0
  }
  let window = 32.0 / denom
  var positions: List[Float] = [0.0]
  if movie.duration > 3.0 * window {
    positions += [movie.duration / 2.0]
    var last = movie.duration - window
    if last < 0.0 {
      last = 0.0
    }
    positions += [last]
  }
  var unique: Map[Str, Any] = {}
  var keys: List[Str] = []
  for position in positions {
    let ffprobe_path = quality.ffprobe_sibling_path(ffmpeg)
    let text = match quality.qrun([ffprobe_path, "-v", "error", "-select_streams", f"{movie.video.index}", "-read_intervals", f"{position.format(precision: 6)}%+#32", "-show_frames", "-show_entries", "frame=side_data_list", "-of", "json", movie.path.display()]) {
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
    let frames = (probe.map_get(doc, "frames")).require(List[Any]) ?? []
    for frame in frames {
      let frame_map = frame.require(Map[Str, Any]) ?? {}
      let entries = (probe.map_get(frame_map, "side_data_list")).require(List[Any]) ?? []
      for entry in entries {
        let entry_map = entry.require(Map[Str, Any]) ?? {}
        let kind = probe.to_str(probe.map_get(entry_map, "side_data_type"))
        if "2094" in kind or "Dolby Vision" in kind {
          return Err(f"cannot preserve dynamic HDR metadata: {kind}")
        }
        if kind == "Mastering display metadata" or kind == "Content light level metadata" {
          let encoded = json.encode(entry) ?? ""
          if !(encoded in keys) {
            keys += [encoded]
            unique[encoded] = entry
          }
        }
      }
    }
  }
  var sorted_keys: List[Str] = []
  for key in keys {
    var result: List[Str] = []
    var inserted = false
    for existing in sorted_keys {
      if !inserted and key < existing {
        result += [key]
        inserted = true
      }
      result += [existing]
    }
    if !inserted {
      result += [key]
    }
    sorted_keys = result
  }
  var out: List[Any] = []
  for key in sorted_keys {
    out += [probe.map_get(unique, key)]
  }
  Ok(out)
}

## Embedded (mov_text) and external subtitle/attachment streams of a movie.
export type StreamsFor = {embedded: List[probe.ProbeStream], external: List[probe.ProbeStream]}

## Partitions preserved tracks into embedded and external sidecars.
export proc streams_for(movie: MovieT) -> Result[StreamsFor, Str] {
  var embedded: List[probe.ProbeStream] = []
  var external: List[probe.ProbeStream] = []
  for track in movie.info.streams {
    if track.index == movie.video.index or track.codec_type == "audio" or is_chapter_track(movie, track) {
      continue
    }
    if track.codec_type == "subtitle" and track.codec_name == "mov_text" {
      embedded += [track]
    } else if track.codec_type == "subtitle" or track.codec_type == "attachment" {
      external += [track]
    } else {
      return Err(f"cannot preserve track {track.index} ({track.codec_type}/{track.codec_name})")
    }
  }
  Ok(StreamsFor(embedded: embedded, external: external))
}

## Whether a video can be stream-copied without re-encode.
export pure remuxable_video(video_stream: probe.ProbeStream) -> Bool {
  video_stream.codec_name == "hevc" and video_stream.profile == "Main 10" and (video_stream.pix_fmt == "yuv420p10le" or video_stream.pix_fmt == "p010le") and !quality.deinterlace(video_stream)
}

## Runs one full encode with the verified VideoToolbox settings.
export proc encode_full(ffmpeg: Str, movie: MovieT, embedded: List[probe.ProbeStream], chosen: Int, output: Path, optimize: Bool, marker: Str, copy_video: Bool) -> Result[Unit, Str] {
  let video_stream = movie.video
  var command: List[Str] = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y", "-noautorotate", "-i", movie.path.display(), "-map", f"0:{video_stream.index}"]
  if copy_video {
    command += ["-c:v", "copy", "-tag:v", "hvc1"]
    command += quality.color_args(video_stream)
  } else {
    command += quality.VIDEO_ENCODER
    command += ["-q:v", f"{chosen}", "-vf", quality.video_filter(video_stream, "p010le"), "-fps_mode", "passthrough", "-enc_time_base:v", "demux", "-video_track_timescale", "90000"]
    command += quality.color_args(video_stream)
  }
  if optimize {
    command += quality.OPTIMIZER_SPEED
  }
  if video_stream.color_transfer == "arib-std-b67" {
    command += ["-bsf:v", "dovi_rpu=strip=1"]
  }
  var audio_ordinal = 0
  for track in probe.audio_streams(movie.info) {
    command += ["-map", f"0:{track.index}", f"-c:a:{audio_ordinal}"]
    if copy_audio(track) {
      command += ["copy"]
    } else {
      command += ["aac_at", f"-b:a:{audio_ordinal}", probe.target_audio_bitrate(track.channels, track.bit_rate / 1000)]
    }
    command += [f"-disposition:a:{audio_ordinal}", disposition(track)]
    audio_ordinal += 1
  }
  var sub_ordinal = 0
  for track in embedded {
    command += ["-map", f"0:{track.index}", f"-c:s:{sub_ordinal}", "copy", f"-disposition:s:{sub_ordinal}", disposition(track)]
    sub_ordinal += 1
  }
  command += ["-map_chapters", "0", "-metadata", f"{OPTIMIZER_TAG}={marker}", "-movflags", "+faststart+use_metadata_tags", output.display()]
  match quality.qrun(command) {
    Ok(_) => Ok(()),
    Err(message) => Err(message),
  }
}

## One expected preserved track: source stream and expected codec.
export type TrackExpect = {source: probe.ProbeStream, codec: Str}

## Validates preserved tracks against actual output tracks.
export proc validate_tracks(expected: List[TrackExpect], actual: List[probe.ProbeStream]) -> Result[Unit, Str] {
  if expected.len() != actual.len() {
    return Err(f"output has {actual.len()} tracks, expected {expected.len()}")
  }
  var i = 0
  while i < expected.len() {
    let source = expected[i].source
    let codec = expected[i].codec
    let output = actual[i]
    if output.codec_type != source.codec_type or output.codec_name != codec or language(output) != language(source) or output.channels != source.channels {
      return Err(f"output did not preserve track {source.index} ({source.codec_type}/{codec}/{language(source)})")
    }
    if source.codec_type == "attachment" and stream_field(output, "extradata_size") != stream_field(source, "extradata_size") {
      return Err(f"output did not preserve track {source.index} ({source.codec_type}/{codec}/{language(source)})")
    }
    if source.channel_layout != "" and output.channel_layout != source.channel_layout {
      return Err(f"output changed channel layout of track {source.index}")
    }
    for key in source.disposition.keys() {
      if truthy(probe.map_get(source.disposition, key)) and !truthy(probe.map_get(output.disposition, key)) {
        return Err(f"output did not preserve disposition of track {source.index}")
      }
    }
    let original = stream_duration(source)
    let encoded = stream_duration(output)
    if original != 0.0 and encoded != 0.0 and quality.abs_float(original - encoded) > 0.15 {
      return Err(f"output did not preserve duration of track {source.index}")
    }
    i += 1
  }
  Ok(())
}

## Sorted video presentation timestamps relative to the first.
export proc presentation_times(ffmpeg: Str, movie: MovieT) -> Result[List[Float], Str] {
  let text = match quality.qrun([quality.ffprobe_sibling_path(ffmpeg), "-v", "error", "-select_streams", f"{movie.video.index}", "-show_entries", "packet=pts_time", "-of", "csv=p=0", movie.path.display()]) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  var times: List[Float] = []
  for row in text.split("\n") {
    if row != "" and !row.starts_with("N/A") {
      times += [probe.to_float(row.split(",")[0])]
    }
  }
  let sorted = quality.sort_floats(times)
  if sorted.is_empty() {
    return Err(f"no video presentation timestamps: {movie.path.display()}")
  }
  let start = sorted[0]
  var out: List[Float] = []
  for timestamp in sorted {
    out += [timestamp - start]
  }
  Ok(out)
}

## First packet PTS of a track.
export proc first_packet_pts(ffmpeg: Str, path: Path, index: Int) -> Result[Float, Str] {
  let text = match quality.qrun([quality.ffprobe_sibling_path(ffmpeg), "-v", "error", "-select_streams", f"{index}", "-show_entries", "packet=pts_time", "-of", "csv=p=0", "-read_intervals", "%+#16", path.display()]) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  for row in text.split("\n") {
    if row != "" and !row.starts_with("N/A") {
      return Ok(probe.to_float(row.split(",")[0]))
    }
  }
  Err(f"no packets for track {index}: {path.display()}")
}

## Audio/video start offset difference source, or null without audio.
export proc av_offset(ffmpeg: Str, info: probe.ProbeInfo, path: Path, video_index: Int) -> Result[Float?, Str] {
  let audios = probe.audio_streams(info)
  if audios.is_empty() {
    return Ok(null)
  }
  let audio_pts = match first_packet_pts(ffmpeg, path, audios[0].index) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let video_pts = match first_packet_pts(ffmpeg, path, video_index) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  Ok(audio_pts - video_pts)
}

pure merged_color(video_stream: probe.ProbeStream) -> Map[Str, Str] {
  var merged: Map[Str, Str] = {color_range: "tv"}
  for tag in quality.color_tags(video_stream) {
    merged[tag.field] = tag.value
  }
  merged
}

## Validates that an output preserved the source's video and audio.
export proc validate_preserved(ffmpeg: Str, movie: MovieT, output: MovieT, directory: Path, swift_source: Path) -> Result[Unit, Str] {
  let source = movie.video
  let encoded = output.video
  if source.width != encoded.width or source.height != encoded.height {
    return Err("output changed video resolution")
  }
  var source_sar = stream_field(source, "sample_aspect_ratio")
  if source_sar == "" {
    source_sar = "1:1"
  }
  var encoded_sar = stream_field(encoded, "sample_aspect_ratio")
  if encoded_sar == "" {
    encoded_sar = "1:1"
  }
  if source_sar != encoded_sar {
    return Err("output changed video sample aspect ratio")
  }
  if !quality.close_rel(quality.fps(source), quality.fps(encoded), 0.002) {
    return Err("output changed video cadence")
  }
  var tolerance = 2.0 / quality.fps(source)
  if tolerance < 0.1 {
    tolerance = 0.1
  }
  if quality.abs_float(movie.duration - output.duration) > tolerance {
    return Err("output changed video duration")
  }
  let source_merged = merged_color(source)
  let encoded_merged = merged_color(encoded)
  for key in source_merged.keys() {
    var encoded_value = ""
    match encoded_merged.get(key) {
      Ok(value) => {
        encoded_value = value ?? ""
      }
      Err(_) => {}
    }
    var source_value = ""
    match source_merged.get(key) {
      Ok(value) => {
        source_value = value ?? ""
      }
      Err(_) => {}
    }
    if encoded_value != source_value {
      return Err("output changed video color or display metadata")
    }
  }
  if display_metadata(source) != display_metadata(encoded) {
    return Err("output changed video color or display metadata")
  }
  let source_color = match color_metadata(ffmpeg, movie) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let encoded_color = match color_metadata(ffmpeg, output) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if source_color != encoded_color {
    return Err("output changed video color or display metadata")
  }
  var expected_audio: List[TrackExpect] = []
  for track in probe.audio_streams(movie.info) {
    var codec = "aac"
    if copy_audio(track) {
      codec = track.codec_name
    }
    expected_audio += [TrackExpect(source: track, codec: codec)]
  }
  match validate_tracks(expected_audio, probe.audio_streams(output.info)) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let original_chapters = chapters_of(movie)
  let encoded_chapters = chapters_of(output)
  if original_chapters.len() != encoded_chapters.len() {
    return Err("output did not preserve chapters")
  }
  var ci = 0
  while ci < original_chapters.len() {
    let a = original_chapters[ci]
    let b = encoded_chapters[ci]
    if quality.abs_float(a.start - b.start) > 0.002 or quality.abs_float(a.end - b.end) > 0.002 or a.title != b.title {
      return Err("output did not preserve chapters")
    }
    ci += 1
  }
  let original_times = match presentation_times(ffmpeg, movie) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let encoded_times = match presentation_times(ffmpeg, output) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if original_times.len() != encoded_times.len() {
    return Err("output changed the video frame count or presentation timestamps")
  }
  var ti = 0
  while ti < original_times.len() {
    if quality.abs_float(original_times[ti] - encoded_times[ti]) > 0.002 {
      return Err("output changed the video frame count or presentation timestamps")
    }
    ti += 1
  }
  let source_offset = match av_offset(ffmpeg, movie.info, movie.path, movie.video.index) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let output_offset = match av_offset(ffmpeg, output.info, output.path, output.video.index) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  match source_offset {
    null => {}
    source_value => {
      match output_offset {
        null => {}
        output_value => {
          if quality.abs_float((source_value ?? 0.0) - (output_value ?? 0.0)) > 0.05 {
            return Err("output changed audio/video synchronization")
          }
        }
      }
    }
  }
  match hardware_decode(output.path, directory, swift_source) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  match quality.qrun([ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y", "-hwaccel", "videotoolbox", "-hwaccel_output_format", "videotoolbox_vld", "-i", output.path.display(), "-map", "0:v", "-map", "0:a?", "-f", "null", "-"]) {
    Ok(_) => Ok(()),
    Err(message) => Err(message),
  }
}

## Validates a converted output fully: delivery plus preservation.
export proc validate_output(ffmpeg: Str, movie: MovieT, output: MovieT, embedded: List[probe.ProbeStream], directory: Path, swift_source: Path) -> Result[Unit, Str] {
  if !output.delivery {
    return Err("output is not HEVC Main 10 hvc1 MP4 with supported tracks")
  }
  var expected: List[TrackExpect] = []
  for track in embedded {
    expected += [TrackExpect(source: track, codec: "mov_text")]
  }
  match validate_tracks(expected, probe.subtitle_streams(output.info)) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  validate_preserved(ffmpeg, movie, output, directory, swift_source)
}

## Extracts external tracks into a Matroska sidecar and validates them.
export proc encode_sidecar(ffmpeg: Str, movie: MovieT, external: List[probe.ProbeStream], sidecar: Path) -> Result[Unit, Str] {
  var command: List[Str] = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y", "-i", movie.path.display()]
  for track in external {
    command += ["-map", f"0:{track.index}"]
  }
  command += ["-map_chapters", "-1", "-c", "copy", "-f", "matroska", sidecar.display()]
  match quality.qrun(command) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let info = match probe.ffprobe(sidecar) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  var expected: List[TrackExpect] = []
  for track in external {
    expected += [TrackExpect(source: track, codec: track.codec_name)]
  }
  validate_tracks(expected, info.streams)
}

## Filename stem without its final extension.
export pure stem_of(name: Str) -> Str {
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

## Lowercased filename extension with dot, or empty.
export pure suffix_of(name: Str) -> Str {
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
    name[dot..].lower()
  }
}

## Resolves a path, falling back to the input on failure.
export proc resolve_path(path: Path) -> Path {
  match path.resolve() {
    Ok(value) => value,
    Err(_) => path,
  }
}

## Replaces a path's filename extension.
export proc replace_suffix(path: Path, suffix: Str) -> Path {
  path.parent / f"{stem_of(path.name)}{suffix}"
}

pure percent1(value: Float) -> Str {
  f"{(value * 100.0).format(precision: 1)}%"
}

## Runs the measured search and holdout gates for one file.
export proc attempt_qualifying(ffmpeg: Str, movie: MovieT, directory: Path, output: Path, embedded: List[probe.ProbeStream], source_size: Int, external_size: Int, optimize: Bool) -> Result[Bool, Str] {
  let model = match quality.model_select(movie.video) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let pair = match quality.scenes(movie.duration, quality.fps(movie.video), 0.5) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let search_scenes = pair.search
  let holdout_scenes = pair.holdout
  let scratch = match fs.temp_sibling(directory / "search-") {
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
  var settings: List[Int] = []
  var search_error = ""
  let reference_result = quality.reel(ffmpeg, movie.path, movie.video, search_scenes, scratch, "search")
  match reference_result {
    Err(message) => {
      search_error = message
    }
    Ok(reference) => {
      match quality.search_candidates(ffmpeg, reference, model, scratch) {
        Ok(value) => {
          settings = value
        }
        Err(message) => {
          search_error = message
        }
      }
    }
  }
  quality.remove_tree(scratch)
  if search_error != "" {
    return Err(search_error)
  }
  if settings.is_empty() {
    print f"{movie.path.display()}: no sampled setting met the VMAF policy ({model.name}); kept original"
    return Ok(false)
  }
  var policy = CONVERT_POLICY_ID
  if optimize {
    policy = OPTIMIZE_POLICY_ID
  }
  var frames = 0
  if !search_scenes.is_empty() {
    frames = search_scenes[0].frames
  }
  let holdout_reference = match quality.reel(ffmpeg, movie.path, movie.video, holdout_scenes, directory, "holdout") {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  var attempt = 0
  for setting in settings {
    let marker = match provenance(policy, model, f"q{setting}-scenes{search_scenes.len()}x{frames}") {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    if attempt > 0 {
      match encode_full(ffmpeg, movie, embedded, setting, output, optimize, marker, false) {
        Ok(_) => {}
        Err(message) => {
          return Err(message)
        }
      }
    } else {
      match encode_full(ffmpeg, movie, embedded, setting, output, optimize, marker, false) {
        Ok(_) => {}
        Err(message) => {
          return Err(message)
        }
      }
    }
    let output_size = match fs.stat(output) {
      Ok(st) => st.size,
      Err(e) => {
        return Err(e.message)
      }
    }
    let total_size = output_size + external_size
    var accepted = false
    if optimize {
      accepted = quality.accepts_size(source_size, total_size)
    } else {
      accepted = quality.within_growth_ceiling(source_size, total_size)
    }
    if !accepted {
      if optimize {
        print f"{movie.path.display()}: q={setting} did not save 10%; trying next qualifying setting if available"
      } else {
        print f"{movie.path.display()}: q={setting} grew past {quality.CONVERT_GROWTH_CEILING}× the source; trying next qualifying setting if available"
      }
      attempt += 1
      continue
    }
    let encoded = match read_movie(output) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    let distorted = match quality.reel(ffmpeg, output, encoded.video, holdout_scenes, directory, "actual") {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    let fidelity = match quality.score_reels(ffmpeg, distorted, holdout_reference, model, directory) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    let _ = distorted.path.remove()
    let savings = 1.0 - total_size.float() / source_size.float()
    print f"{movie.path.display()}: q={setting}, {model.name} holdout mean={fidelity.mean.format(precision: 2)}, p5={fidelity.fifth_percentile.format(precision: 2)}, savings={percent1(savings)}"
    if quality.fidelity_qualifies(fidelity) {
      return Ok(true)
    }
    attempt += 1
  }
  if optimize {
    print f"{movie.path.display()}: no final encode met both gates; kept original"
  } else {
    print f"{movie.path.display()}: no final encode met the fidelity gate within the growth ceiling; kept original"
  }
  Ok(false)
}

## Optimizes one file if a qualifying smaller encode exists.
export proc optimize_file(ffmpeg: Str, movie: MovieT, directory: Path, output: Path, embedded: List[probe.ProbeStream], external_size: Int, source_size: Int) -> Result[Bool, Str] {
  attempt_qualifying(ffmpeg, movie, directory, output, embedded, source_size, external_size, true)
}

## Converts one file to delivery format.
export proc convert_file(ffmpeg: Str, movie: MovieT, directory: Path, output: Path, embedded: List[probe.ProbeStream], external_size: Int, source_size: Int) -> Result[Bool, Str] {
  if remuxable_video(movie.video) {
    let model = match quality.model_select(movie.video) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    let marker = match provenance(CONVERT_POLICY_ID, model, "copy") {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    match encode_full(ffmpeg, movie, embedded, 0, output, false, marker, true) {
      Ok(_) => {}
      Err(message) => {
        return Err(message)
      }
    }
    print f"{movie.path.display()}: video stream-copied; fidelity trivially preserved"
    return Ok(true)
  }
  attempt_qualifying(ffmpeg, movie, directory, output, embedded, source_size, external_size, false)
}

proc process_staged(ffmpeg: Str, path: Path, helper_dir: Path, swift_source: Path, optimize: Bool, in_place: Bool, movie: MovieT, identity: publish.SourceIdentity, destination: Path, embedded: List[probe.ProbeStream], external: List[probe.ProbeStream], directory: Path) -> Result[Unit, Str] {
  let staged = directory / destination.name
  var pairs: List[publish.PublishPair] = []
  var sidecar_size = 0
  if !external.is_empty() {
    let sidecar = replace_suffix(staged, ".mks")
    match encode_sidecar(ffmpeg, movie, external, sidecar) {
      Ok(_) => {}
      Err(message) => {
        return Err(message)
      }
    }
    sidecar_size = match fs.stat(sidecar) {
      Ok(st) => st.size,
      Err(e) => {
        return Err(e.message)
      }
    }
    pairs += [publish.PublishPair(staged: sidecar, output: replace_suffix(destination, ".mks"))]
  }
  var produced = false
  if optimize {
    produced = match optimize_file(ffmpeg, movie, directory, staged, embedded, sidecar_size, identity.size) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
  } else {
    produced = match convert_file(ffmpeg, movie, directory, staged, embedded, sidecar_size, identity.size) {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
  }
  if !produced {
    return Ok(())
  }
  let output_movie = match read_movie(staged) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  match validate_output(ffmpeg, movie, output_movie, embedded, helper_dir, swift_source) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let current_identity = match publish.source_identity(path) {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    }
  }
  if current_identity != identity {
    return Err("source changed before publication")
  }
  if !in_place {
    pairs += [publish.PublishPair(staged: staged, output: destination)]
  }
  for pair in pairs {
    match publish.fsync_file(pair.staged) {
      Ok(_) => {}
      Err(e) => {
        return Err(e.message)
      }
    }
  }
  let published = match publish.publish_outputs_tracked(pairs) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if in_place {
    if !published.is_empty() {
      match publish.fsync_directory(path.parent) {
        Ok(_) => {}
        Err(e) => {
          return Err(e.message)
        }
      }
    }
    match publish.atomic_replace(staged, destination, identity) {
      Ok(_) => {}
      Err(message) => {
        var i = published.len() - 1
        while i >= 0 {
          let _ = publish.remove_if_same_identity(published[i].output, published[i].identity)
          i -= 1
        }
        return Err(message)
      }
    }
  }
  match publish.fsync_directory(path.parent) {
    Ok(_) => Ok(()),
    Err(e) => Err(e.message),
  }
}

## Processes one file for optimize or convert.
export proc process_file(ffmpeg: Str, raw_path: Path, helper_dir: Path, swift_source: Path, optimize: Bool, in_place: Bool) -> Result[Unit, Str] {
  if in_place and (raw_path.is_symlink() or suffix_of(raw_path.name) != ".mp4") {
    print f"{raw_path.display()}: in-place requires a regular .mp4 path; kept original"
    return Ok(())
  }
  let path = resolve_path(raw_path)
  let identity = match publish.source_identity(path) {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    }
  }
  let movie = match read_movie(path) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let tag = optimizer_tag(movie)
  var policy = CONVERT_POLICY_ID
  if optimize {
    policy = OPTIMIZE_POLICY_ID
  }
  let status = provenance_status(tag.text, tag.present, policy)
  if movie.delivery and (status == "current" or !optimize) {
    match hardware_decode(path, helper_dir, swift_source) {
      Ok(_) => {}
      Err(message) => {
        return Err(message)
      }
    }
    if optimize {
      print f"{path.display()}: already optimized"
    } else {
      print f"{path.display()}: already in delivery format"
    }
    return Ok(())
  }
  if movie.delivery and status == "stale" {
    var prior = "None"
    if tag.present {
      prior = tag.text
    }
    print f"{path.display()}: prior policy {prior}; kept original"
    return Ok(())
  }
  var suffix_name = "converted"
  if optimize {
    suffix_name = "optimized"
  }
  var destination = path
  if !in_place {
    destination = path.parent / f"{stem_of(path.name)}-{suffix_name}.mp4"
  }
  if !in_place and publish.lexists(destination) {
    print f"{path.display()}: destination exists; kept original: {destination.display()}"
    return Ok(())
  }
  let pix = movie.video.pix_fmt
  let playable_pix = pix == "yuv420p" or pix == "yuvj420p" or pix == "yuv420p10le" or pix == "p010le" or pix == "nv12"
  if quality.fps(movie.video) <= 0.0 or movie.duration.format() == "NaN" or movie.duration.format() == "inf" or movie.duration <= 0.0 or !playable_pix {
    return Err("source needs a known cadence, duration and 8- or 10-bit 4:2:0 video")
  }
  let side_data = (probe.map_get(movie.video.raw, "side_data_list")).require(List[Any]) ?? []
  for item in side_data {
    let entry = item.require(Map[Str, Any]) ?? {}
    if "DOVI" in probe.to_str(probe.map_get(entry, "side_data_type")) {
      return Err("cannot preserve Dolby Vision")
    }
  }
  let partitioned = match streams_for(movie) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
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
  let outcome = process_staged(ffmpeg, path, helper_dir, swift_source, optimize, in_place, movie, identity, destination, partitioned.embedded, partitioned.external, workspace)
  quality.remove_tree(workspace)
  match outcome {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  var written = f"{path.display()}: wrote {destination.display()}"
  if !partitioned.external.is_empty() {
    written += f" and {replace_suffix(destination, ".mks").display()}"
  }
  print $written
  Ok(())
}

proc walk_sources(directory: Path, below: List[Str], out: List[Path]) -> List[Path] {
  var result = out
  for entry in quality.list_children(directory) {
    if entry.kind == "dir" {
      result = walk_sources(entry.path, below + [entry.name], result)
    } else if entry.kind == "file" {
      var skipped = false
      for part in below {
        if part.starts_with(".movie-") or part.starts_with(".movies-encode-") or part.starts_with(".publishing-") {
          skipped = true
        }
      }
      if !skipped and lower_list_contains(probe.VIDEO_EXTENSIONS, suffix_of(entry.name)) {
        result += [entry.path]
      }
    }
  }
  result
}

pure lower_list_contains(values: List[Str], wanted: Str) -> Bool {
  var found = false
  for value in values {
    if value.lower() == wanted {
      found = true
    }
  }
  found
}

proc sort_paths(paths: List[Path]) -> List[Path] {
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

## Collects source movie files from file and directory arguments.
export proc collect_sources(paths: List[Path]) -> List[Path] {
  var sources: List[Path] = []
  var seen: List[Str] = []
  for path in paths {
    var candidates: List[Path] = []
    var is_dir = false
    var is_file = false
    match fs.stat(path) {
      Ok(st) => {
        is_dir = st.kind == "dir"
        is_file = st.kind == "file"
      }
      Err(_) => {}
    }
    if is_dir {
      candidates = sort_paths(walk_sources(path, [], []))
    } else if is_file {
      candidates = [path]
    } else {
      eprint f"Skipping missing path: {path.display()}"
      continue
    }
    for candidate in candidates {
      var key = candidate.display()
      key = resolve_path(candidate).display()
      if !(key in seen) {
        seen += [key]
        sources += [candidate]
      }
    }
  }
  sources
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

## Processes many files; Ok(1) when any file failed (already reported).
export proc process_paths_cmd(ffmpeg: Str, paths: List[Path], swift_source: Path, optimize: Bool, in_place: Bool) -> Result[Int, Str] {
  let sources = collect_sources(paths)
  if sources.is_empty() {
    return Err("No input files found.")
  }
  let workspace = match make_temp_workspace("tool-movies-") {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  var failed = false
  for path in sources {
    match process_file(ffmpeg, path, workspace, swift_source, optimize, in_place) {
      Ok(_) => {}
      Err(message) => {
        eprint f"{path.display()}: {message}"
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

## Prints probe JSON and delivery status for one file.
export proc inspect_cmd(ffmpeg: Str, path: Path, swift_source: Path) -> Result[Unit, Str] {
  let resolved = resolve_path(path)
  let movie = match read_movie(resolved) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let encoded = json.encode(movie.info.raw, pretty: true) ?? "{}"
  print $encoded
  if movie.delivery {
    let workspace = match make_temp_workspace("tool-movies-") {
      Ok(value) => value,
      Err(message) => {
        return Err(message)
      }
    }
    let decode_result = hardware_decode(movie.path, workspace, swift_source)
    quality.remove_tree(workspace)
    match decode_result {
      Ok(_) => {}
      Err(message) => {
        return Err(message)
      }
    }
    print "Delivery format: yes; required VideoToolbox hardware decode: passed"
  } else {
    print "Delivery format: no"
  }
  Ok(())
}

## Prints sampled fidelity comparison of two movies.
export proc compare_cmd(ffmpeg: Str, original: Path, candidate: Path) -> Result[Unit, Str] {
  let source_path = resolve_path(original)
  let candidate_path = resolve_path(candidate)
  let source = match read_movie(source_path) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let output = match read_movie(candidate_path) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if quality.abs_float(source.duration - output.duration) > 0.1 {
    return Err("cannot compare movies of different durations")
  }
  let workspace = match make_temp_workspace("tool-compare-") {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let compared = quality.compare_samples(ffmpeg, source.path, source.video, output.path, output.video, source.duration, workspace)
  quality.remove_tree(workspace)
  let result = match compared {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let size = match fs.stat(source.path) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  let result_size = match fs.stat(output.path) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  let savings = 1.0 - result_size.float() / size.float()
  print f"{result.model.name}, {result.frames} sampled frames: mean={result.fidelity.mean.format(precision: 2)}, p5={result.fidelity.fifth_percentile.format(precision: 2)}; video containers {size} -> {result_size} bytes ({percent1(savings)} savings)"
  Ok(())
}
