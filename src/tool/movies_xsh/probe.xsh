##! ffprobe JSON parsing, value records, and quality analysis.
##! Mirrors the Python movies.probe records and scoring.

## Container format record from ffprobe output.
export type ProbeFormat = {
  duration: Float,
  size: Int,
  bit_rate: Int,
  raw: Map[Str, Any],
}

## One ffprobe value record.
export type ProbeStream = {
  index: Int,
  codec_type: Str,
  codec_name: Str,
  profile: Str,
  width: Int,
  height: Int,
  pix_fmt: Str,
  bits_per_raw_sample: Str,
  avg_frame_rate: Str,
  r_frame_rate: Str,
  field_order: Str,
  bit_rate: Int,
  color_transfer: Str,
  color_primaries: Str,
  color_space: Str,
  color_range: Str,
  channels: Int,
  channel_layout: Str,
  disposition: Map[Str, Any],
  tags: Map[Str, Any],
  raw: Map[Str, Any],
}

## Color transfers carrying HDR metadata.
export const HDR_TRANSFERS: List[Str] = ["smpte2084", "arib-std-b67"]
## Subtitle codecs carried as text rather than images.
export const TEXT_SUB_CODECS: List[Str] = ["subrip", "ass", "ssa", "webvtt", "mov_text", "text", "ttml", "srt"]
## Filename extensions treated as movies.
export const VIDEO_EXTENSIONS: List[Str] = [".mkv", ".mp4", ".avi", ".mov", ".webm", ".m4v", ".ts", ".wmv", ".flv"]

## Full ffprobe result.
export type ProbeInfo = {
  streams: List[ProbeStream],
  format: ProbeFormat,
  raw: Map[Str, Any],
}

## Map lookup returning null for a missing key.
export pure map_get(m: Map[Str, Any], key: Str) -> Any {
  m.get(key) ?? null
}

## Truncates a float toward zero.
export pure trunc_float(value: Float) -> Int {
  if value >= 0.0 {
    match value.floor() {
      Ok(n) => n,
      Err(_) => 0,
    }
  } else {
    match value.ceil() {
      Ok(n) => n,
      Err(_) => 0,
    }
  }
}

## Python int() coercion over JSON values.
export pure to_int(value: Any) -> Int {
  var out = 0
  match value.require(Int) {
    Ok(n) => {
      out = n
    }
    Err(_) => {
      match value.require(Float) {
        Ok(f) => {
          out = trunc_float(f)
        }
        Err(_) => {
          match value.require(Str) {
            Ok(s) => {
              out = s.trim().parse_int() ?? 0
            }
            Err(_) => {}
          }
        }
      }
    }
  }
  out
}

## Python float() coercion over JSON values.
export pure to_float(value: Any) -> Float {
  var out = 0.0
  match value.require(Float) {
    Ok(f) => {
      out = f
    }
    Err(_) => {
      match value.require(Int) {
        Ok(n) => {
          out = n.float()
        }
        Err(_) => {
          match value.require(Str) {
            Ok(s) => {
              out = s.trim().parse_float() ?? 0.0
            }
            Err(_) => {}
          }
        }
      }
    }
  }
  out
}

## Python str() coercion over JSON values for the shapes ffprobe emits.
export pure to_str(value: Any) -> Str {
  var out = ""
  match value.require(Str) {
    Ok(s) => {
      out = s
    }
    Err(_) => {
      match value.require(Int) {
        Ok(n) => {
          out = f"{n}"
        }
        Err(_) => {
          match value.require(Bool) {
            Ok(b) => {
              out = if b { "True" } else { "False" }
            }
            Err(_) => {}
          }
        }
      }
    }
  }
  out
}

pure to_str_default(value: Any, default: Str) -> Str {
  let text = to_str(value)
  if text == "" {
    default
  } else {
    text
  }
}

pure to_map(value: Any) -> Map[Str, Any] {
  value.require(Map[Str, Any]) ?? {}
}

## Parses an ffprobe format object.
export pure format_from_json(data: Map[Str, Any]) -> ProbeFormat {
  ProbeFormat(
    duration: to_float(map_get(data, "duration")),
    size: to_int(map_get(data, "size")),
    bit_rate: to_int(map_get(data, "bit_rate")),
    raw: data,
  )
}

## Parses one ffprobe value object.
export pure stream_from_json(data: Map[Str, Any]) -> ProbeStream {
  ProbeStream(
    index: to_int(map_get(data, "index")),
    codec_type: to_str(map_get(data, "codec_type")),
    codec_name: to_str_default(map_get(data, "codec_name"), "unknown"),
    profile: to_str(map_get(data, "profile")),
    width: to_int(map_get(data, "width")),
    height: to_int(map_get(data, "height")),
    pix_fmt: to_str(map_get(data, "pix_fmt")),
    bits_per_raw_sample: to_str(map_get(data, "bits_per_raw_sample")),
    avg_frame_rate: to_str_default(map_get(data, "avg_frame_rate"), "0/1"),
    r_frame_rate: to_str_default(map_get(data, "r_frame_rate"), "0/1"),
    field_order: to_str(map_get(data, "field_order")),
    bit_rate: to_int(map_get(data, "bit_rate")),
    color_transfer: to_str(map_get(data, "color_transfer")),
    color_primaries: to_str(map_get(data, "color_primaries")),
    color_space: to_str(map_get(data, "color_space")),
    color_range: to_str(map_get(data, "color_range")),
    channels: to_int(map_get(data, "channels")),
    channel_layout: to_str(map_get(data, "channel_layout")),
    disposition: to_map(map_get(data, "disposition")),
    tags: to_map(map_get(data, "tags")),
    raw: data,
  )
}

## Parses a full ffprobe JSON document.
export pure info_from_json(data: Map[Str, Any]) -> ProbeInfo {
  var streams: List[ProbeStream] = []
  let raw_streams = map_get(data, "streams").require(List[Any]) ?? []
  for entry in raw_streams {
    streams += [stream_from_json(to_map(entry))]
  }
  ProbeInfo(streams: streams, format: format_from_json(to_map(map_get(data, "format"))), raw: data)
}

## Format field lookup: record field first, then raw passthrough.
export pure format_get(format: ProbeFormat, key: Str) -> Any {
  match key {
    "duration" => format.duration,
    "size" => format.size,
    "bit_rate" => format.bit_rate,
    else => map_get(format.raw, key),
  }
}

## Stream field lookup: record field first, then raw passthrough.
export pure stream_get(value: ProbeStream, key: Str) -> Any {
  match key {
    "index" => value.index,
    "codec_type" => value.codec_type,
    "codec_name" => value.codec_name,
    "profile" => value.profile,
    "width" => value.width,
    "height" => value.height,
    "pix_fmt" => value.pix_fmt,
    "bits_per_raw_sample" => value.bits_per_raw_sample,
    "avg_frame_rate" => value.avg_frame_rate,
    "r_frame_rate" => value.r_frame_rate,
    "field_order" => value.field_order,
    "bit_rate" => value.bit_rate,
    "color_transfer" => value.color_transfer,
    "color_primaries" => value.color_primaries,
    "color_space" => value.color_space,
    "color_range" => value.color_range,
    "channels" => value.channels,
    "channel_layout" => value.channel_layout,
    "disposition" => value.disposition,
    "tags" => value.tags,
    else => map_get(value.raw, key),
  }
}

## Returns a copy of the value with a replaced bitrate.
export pure stream_with_bit_rate(value: ProbeStream, bit_rate: Int) -> ProbeStream {
  var raw = value.raw
  raw = raw.set("bit_rate", f"{bit_rate}")
  stream_from_json(raw)
}

pure path_suffix(filename: Str) -> Str {
  var suffix = ""
  var i = filename.byte_len() - 1
  while i >= 0 {
    let ch = filename[i..i + 1]
    if ch == "/" {
      return suffix
    }
    if ch == "." {
      return f".{suffix}"
    }
    suffix = ch + suffix
    i -= 1
  }
  suffix
}

pure is_image_extension(suffix: Str) -> Bool {
  match suffix {
    ".jpg" => true,
    ".jpeg" => true,
    ".png" => true,
    ".webp" => true,
    ".gif" => true,
    ".bmp" => true,
    ".tif" => true,
    ".tiff" => true,
    ".avif" => true,
    else => false,
  }
}

## True when a video-typed value is really cover art or thumbnails.
export pure is_image_video_stream(value: ProbeStream) -> Bool {
  if value.codec_type != "video" {
    return false
  }
  for key in ["attached_pic", "still_image", "timed_thumbnails"] {
    if to_int(map_get(value.disposition, key)) != 0 {
      return true
    }
  }
  let mimetype = to_str(map_get(value.tags, "mimetype")).lower()
  if mimetype.starts_with("image/") {
    return true
  }
  let filename = to_str(map_get(value.tags, "filename")).lower()
  is_image_extension(path_suffix(filename))
}

## Video streams excluding attached pictures.
export pure video_streams(info: ProbeInfo) -> List[ProbeStream] {
  var out: List[ProbeStream] = []
  for value in info.streams {
    if value.codec_type == "video" and !is_image_video_stream(value) {
      out += [value]
    }
  }
  out
}

## Audio streams in order.
export pure audio_streams(info: ProbeInfo) -> List[ProbeStream] {
  var out: List[ProbeStream] = []
  for value in info.streams {
    if value.codec_type == "audio" {
      out += [value]
    }
  }
  out
}

## Subtitle streams in order.
export pure subtitle_streams(info: ProbeInfo) -> List[ProbeStream] {
  var out: List[ProbeStream] = []
  for value in info.streams {
    if value.codec_type == "subtitle" {
      out += [value]
    }
  }
  out
}

## Whether a video codec can be decoded by AVFoundation.
export pure avfoundation_decodable(codec_name: Str) -> Bool {
  match codec_name {
    "h264" => true,
    "hevc" => true,
    "mpeg4" => true,
    else => false,
  }
}

## First video value, if any.
export pure first_video(info: ProbeInfo) -> ProbeStream? {
  let videos = video_streams(info)
  if videos.is_empty() {
    null
  } else {
    videos[0]
  }
}

## Parses an ffprobe frame-rate rational.
export pure parse_fps(rate: Str) -> Float {
  let parts = rate.split("/")
  if parts.len() != 2 {
    return 0.0
  }
  let den = parts[1].trim().parse_int() ?? 0
  if den == 0 {
    return 0.0
  }
  let num = parts[0].trim().parse_int() ?? 0
  num.float() / den.float()
}

pure round_half_even(value: Float) -> Int {
  let floor = match value.floor() {
    Ok(n) => n,
    Err(_) => 0,
  }
  let frac = value - floor.float()
  var rounded = floor
  if frac > 0.5 {
    rounded = floor + 1
  } else if frac == 0.5 and floor % 2 == 1 {
    rounded = floor + 1
  }
  rounded
}

pure round_dp(value: Float, places: Int) -> Float {
  var factor = 1.0
  for _ in range(places) {
    factor *= 10.0
  }
  round_half_even(value * factor).float() / factor
}

## Resolution-normalizes BPP against the 1080p reference.
export pure norm_bpp(bpp: Float, width: Int, height: Int) -> Float {
  let pixels = width * height
  if pixels > 0 {
    bpp * (pixels.float() / 2073600.0).sqrt()
  } else {
    bpp
  }
}

## Codec tier and display name for a coding name.
export type CodecTier = {tier: Str, display: Str}

## Video codec tier/display lookup.
export pure video_codec(codec_name: Str) -> CodecTier {
  match codec_name {
    "hevc" => CodecTier(tier: "A", display: "H.265/HEVC"),
    "av1" => CodecTier(tier: "A", display: "AV1"),
    "vp9" => CodecTier(tier: "A", display: "VP9"),
    "h264" => CodecTier(tier: "B", display: "H.264/AVC"),
    "vp8" => CodecTier(tier: "B", display: "VP8"),
    "mpeg4" => CodecTier(tier: "C", display: "MPEG-4/Xvid"),
    "msmpeg4v3" => CodecTier(tier: "C", display: "DivX"),
    "msmpeg4v2" => CodecTier(tier: "C", display: "DivX"),
    "mpeg2video" => CodecTier(tier: "C", display: "MPEG-2"),
    "mpeg1video" => CodecTier(tier: "C", display: "MPEG-1"),
    "vc1" => CodecTier(tier: "C", display: "VC-1"),
    "wmv3" => CodecTier(tier: "C", display: "WMV3"),
    "wmv2" => CodecTier(tier: "C", display: "WMV2"),
    "wmv1" => CodecTier(tier: "C", display: "WMV1"),
    "theora" => CodecTier(tier: "C", display: "Theora"),
    "h263" => CodecTier(tier: "C", display: "H.263"),
    else => CodecTier(tier: "?", display: codec_name),
  }
}

## Audio codec tier/display lookup.
export pure audio_codec(codec_name: Str) -> CodecTier {
  match codec_name {
    "flac" => CodecTier(tier: "L", display: "FLAC"),
    "truehd" => CodecTier(tier: "L", display: "TrueHD"),
    "alac" => CodecTier(tier: "L", display: "ALAC"),
    "pcm_s16le" => CodecTier(tier: "L", display: "PCM/16"),
    "pcm_s24le" => CodecTier(tier: "L", display: "PCM/24"),
    "pcm_s32le" => CodecTier(tier: "L", display: "PCM/32"),
    "dts" => CodecTier(tier: "A", display: "DTS"),
    "aac" => CodecTier(tier: "A", display: "AAC"),
    "eac3" => CodecTier(tier: "A", display: "E-AC3"),
    "ac3" => CodecTier(tier: "A", display: "AC3"),
    "opus" => CodecTier(tier: "A", display: "Opus"),
    "mp3" => CodecTier(tier: "B", display: "MP3"),
    "vorbis" => CodecTier(tier: "B", display: "Vorbis"),
    "mp2" => CodecTier(tier: "C", display: "MP2"),
    "wmav2" => CodecTier(tier: "C", display: "WMA"),
    "wmav1" => CodecTier(tier: "C", display: "WMA"),
    "wmapro" => CodecTier(tier: "C", display: "WMA Pro"),
    else => CodecTier(tier: "?", display: codec_name),
  }
}

## Per-tier BPP color zone bounds.
export type BppRange = {red_low: Float, yellow_low: Float, yellow_high: Float, red_high: Float}

## BPP ranges for a tier, or null for unknown tiers.
export pure bpp_range(tier: Str) -> BppRange? {
  match tier {
    "A" => BppRange(red_low: 0.006, yellow_low: 0.010, yellow_high: 0.070, red_high: 0.200),
    "B" => BppRange(red_low: 0.020, yellow_low: 0.040, yellow_high: 0.200, red_high: 0.400),
    "C" => BppRange(red_low: 0.040, yellow_low: 0.060, yellow_high: 0.350, red_high: 0.700),
    else => null,
  }
}

pure bit_depth(value: ProbeStream) -> Int {
  if value.bits_per_raw_sample != "" {
    let parsed = value.bits_per_raw_sample.trim().parse_int() ?? 0
    if parsed != 0 {
      return parsed
    }
  }
  for depth in [16, 12, 10] {
    if f"{depth}" in value.pix_fmt {
      return depth
    }
  }
  if value.pix_fmt != "" {
    8
  } else {
    0
  }
}

pure fps_label(fps: Float) -> Str {
  var text = fps.format(precision: 3)
  while text.ends_with("0") {
    text = text[..text.byte_len() - 1]
  }
  if text.ends_with(".") {
    text = text[..text.byte_len() - 1]
  }
  text
}

## Analyzed video stream summary.
export type VideoInfo = {
  codec_name: Str,
  codec: Str,
  tier: Str,
  width: Int,
  height: Int,
  fps: Str,
  fps_raw: Float,
  br_mbps: Float,
  bpp: Float,
  bit_depth: Int,
  field_order: Str,
}

## Video analysis with flags.
export type VideoAnalysis = {info: VideoInfo, flags: List[Str]}

## Analyzes one video stream.
export pure analyze_video(value: ProbeStream) -> VideoAnalysis {
  let codec_name = value.codec_name.lower()
  let looked_up = video_codec(codec_name)
  let fps = parse_fps(value.avg_frame_rate)
  let effective_fps = if fps != 0.0 { fps } else { parse_fps(value.r_frame_rate) }
  var bpp = 0.0
  if value.width != 0 and value.height != 0 and effective_fps != 0.0 and value.bit_rate != 0 {
    bpp = value.bit_rate.float() / (value.width.float() * value.height.float() * effective_fps)
  }
  let info = VideoInfo(
    codec_name: codec_name,
    codec: looked_up.display,
    tier: looked_up.tier,
    width: value.width,
    height: value.height,
    fps: fps_label(effective_fps),
    fps_raw: effective_fps,
    br_mbps: round_dp(value.bit_rate.float() / 1000000.0, 2),
    bpp: round_dp(bpp, 4),
    bit_depth: bit_depth(value),
    field_order: value.field_order,
  )
  var flags: List[Str] = []
  if looked_up.tier == "C" {
    flags += ["old_codec"]
  } else if looked_up.tier == "B" {
    flags += ["not_h265"]
  } else if looked_up.tier == "?" {
    flags += [f"unknown_codec:{codec_name}"]
  }
  let range = bpp_range(looked_up.tier)
  if bpp != 0.0 and range != null {
    let bounds = range
    let normalized = norm_bpp(bpp, value.width, value.height)
    if bpp > bounds.red_high or normalized > bounds.red_high {
      flags += ["bloated"]
    } else if normalized < bounds.red_low {
      flags += ["thin"]
    }
  }
  if value.field_order != "" and value.field_order != "progressive" and value.field_order != "unknown" {
    flags += [f"interlaced:{value.field_order}"]
  }
  VideoAnalysis(info: info, flags: flags)
}

## Analyzed audio stream summary.
export type AudioInfo = {
  codec_name: Str,
  codec: Str,
  tier: Str,
  ch: Str,
  channels: Int,
  br_kbps: Int?,
  lang: Str,
}

## Audio analysis with flags.
export type AudioAnalysis = {info: AudioInfo, flags: List[Str]}

pure min_kbps_per_ch(codec_name: Str) -> Int {
  match codec_name {
    "opus" => 16,
    "aac" => 24,
    "vorbis" => 24,
    "ac3" => 32,
    "eac3" => 32,
    "dts" => 32,
    "mp3" => 48,
    "mp2" => 64,
    else => 32,
  }
}

## Analyzes one audio stream.
export pure analyze_audio(value: ProbeStream) -> AudioAnalysis {
  let codec_name = value.codec_name.lower()
  var looked_up = audio_codec(codec_name)
  if codec_name == "dts" and "MA" in value.profile.upper() {
    looked_up = CodecTier(tier: "L", display: "DTS-HD MA")
  } else if codec_name == "dts" and value.profile != "" {
    looked_up = CodecTier(tier: looked_up.tier, display: f"DTS ({value.profile})")
  }
  var ch_label = "?"
  if value.channels != 0 {
    ch_label = match value.channels {
      1 => "mono",
      2 => "stereo",
      6 => "5.1",
      8 => "7.1",
      else => f"{value.channels}ch",
    }
  } else if value.channel_layout != "" {
    ch_label = value.channel_layout
  }
  var br_kbps: Int? = null
  if value.bit_rate != 0 {
    br_kbps = round_half_even(value.bit_rate.float() / 1000.0)
  }
  let info = AudioInfo(
    codec_name: codec_name,
    codec: looked_up.display,
    tier: looked_up.tier,
    ch: ch_label,
    channels: value.channels,
    br_kbps: br_kbps,
    lang: to_str(map_get(value.tags, "language")),
  )
  var flags: List[Str] = []
  if looked_up.tier == "C" {
    flags += ["old_audio"]
  } else if looked_up.tier == "B" and codec_name == "mp3" {
    flags += ["mp3_audio"]
  }
  let kbps = br_kbps
  if looked_up.tier != "L" and kbps != null and kbps != 0 and value.channels != 0 {
    if kbps < min_kbps_per_ch(codec_name) * value.channels {
      flags += ["low_audio_br"]
    }
  }
  AudioAnalysis(info: info, flags: flags)
}

## Human-readable subtitle stream description.
export pure describe_sub(value: ProbeStream) -> Str {
  let codec = value.codec_name.lower()
  var lang = to_str(map_get(value.tags, "language"))
  if lang == "" {
    lang = "und"
  }
  var kind = codec
  if kind == "" {
    kind = "?"
  }
  match codec {
    "subrip" => f"{lang} (soft)",
    "ass" => f"{lang} (soft)",
    "ssa" => f"{lang} (soft)",
    "webvtt" => f"{lang} (soft)",
    "mov_text" => f"{lang} (soft)",
    "text" => f"{lang} (soft)",
    "ttml" => f"{lang} (soft)",
    "srt" => f"{lang} (soft)",
    "hdmv_pgs_subtitle" => f"{lang} (image)",
    "dvd_subtitle" => f"{lang} (image)",
    "pgssub" => f"{lang} (image)",
    "vobsub" => f"{lang} (image)",
    "dvbsub" => f"{lang} (image)",
    "dvb_teletext" => f"{lang} (image)",
    else => f"{lang} ({kind})",
  }
}

## Quality score with reasons.
export type QualityScore = {score: Int, reasons: List[Str]}

## Scores how good a video encode already is (0-100).
export pure quality_score(info: VideoInfo, flags: List[Str]) -> QualityScore {
  var score = 0
  var reasons: List[Str] = []
  var flag_keys: List[Str] = []
  for flag in flags {
    flag_keys += [flag.split(":")[0]]
  }
  if info.codec_name == "av1" {
    score += 50
    reasons += [f"modern codec ({info.codec})"]
  } else if info.codec_name == "hevc" or info.codec_name == "vp9" {
    score += 35
    reasons += [f"modern codec ({info.codec})"]
  } else if info.tier == "B" {
    score += 30
    reasons += [f"decent codec ({info.codec})"]
  }
  let normalized = norm_bpp(info.bpp, info.width, info.height)
  let range = bpp_range(info.tier)
  if normalized != 0.0 and range != null and "bloated" not in flag_keys and "thin" not in flag_keys {
    let bounds = range
    if normalized >= bounds.yellow_low and normalized <= bounds.yellow_high and (info.tier == "A" or info.bpp <= bounds.yellow_high) {
      score += 40
      reasons += [f"healthy BPP ({info.bpp.format(precision: 4)})"]
    } else {
      score += 20
      reasons += [f"acceptable BPP ({info.bpp.format(precision: 4)})"]
    }
  }
  if info.bit_depth >= 10 {
    score += 20
    reasons += [f"{info.bit_depth}-bit"]
  } else if info.bit_depth == 8 {
    score += 10
  }
  if score > 100 {
    score = 100
  }
  QualityScore(score: score, reasons: reasons)
}

## AAC target bitrate string: 256k stereo, ~64k/ch surround, capped at 448k.
export pure target_audio_bitrate(channels: Int, source_kbps: Int?) -> Str {
  var target = 256
  if channels > 2 {
    target = 64 * channels
    if target > 448 {
      target = 448
    }
  }
  let source = source_kbps
  if source != null and source != 0 and source >= 64 and source < target {
    return f"{source}k"
  }
  f"{target}k"
}

pure float_or(value: Any, fallback: Float) -> Float {
  match value.require(Str) {
    Ok(s) => s.trim().parse_float() ?? fallback,
    Err(_) => {
      let plain = to_float(value)
      if plain == 0.0 {
        match value.require(Float) {
          Ok(_) => plain,
          Err(_) => fallback,
        }
      } else {
        plain
      }
    }
  }
}

## Estimates bitrate from ffprobe packet entries.
export pure packet_bitrate_of(packets: List[Any]) -> Int? {
  if packets.len() < 2 {
    return null
  }
  var total_bytes = 0
  var duration = 0.0
  var first_pts: Float? = null
  var last_pts: Float? = null
  var last_duration = 0.0
  for entry in packets {
    let pkt = to_map(entry)
    total_bytes += to_int(map_get(pkt, "size"))
    let pkt_duration = to_float(map_get(pkt, "duration_time"))
    if pkt_duration > 0.0 {
      duration += pkt_duration
      last_duration = pkt_duration
    }
    let pts = float_or(map_get(pkt, "pts_time"), -1.0)
    if pts >= 0.0 {
      if first_pts == null {
        first_pts = pts
      }
      last_pts = pts
    }
  }
  if total_bytes <= 0 {
    return null
  }
  if duration <= 0.0 and first_pts != null and last_pts != null {
    duration = last_pts - first_pts + last_duration
  }
  if duration <= 0.0 {
    return null
  }
  trunc_float(total_bytes.float() * 8.0 / duration)
}

proc packet_bitrate(path: Path, audio_ordinal: Int, read_interval: Str?, timeout_secs: Int) -> Result[Int?, Str] {
  var argv: List[Str] = ["ffprobe", "-v", "quiet", "-select_streams", f"a:{audio_ordinal}"]
  let interval = read_interval
  if interval != null and interval != "" {
    argv += ["-read_intervals", interval]
  }
  argv += ["-show_packets", "-show_entries", "packet=size,pts_time,duration_time", "-print_format", "json", path.display()]
  let limit = time.seconds(timeout_secs)
  var captured_stdout = ""
  var captured_code = 1
  match try run.capture --text --timeout=limit @argv {
    Ok(captured) => {
      captured_stdout = captured.stdout
      captured_code = captured.status.exit_code() ?? 1
    }
    Err(_) => {}
  }
  if captured_code != 0 {
    return Ok(null)
  }
  match json.decode(captured_stdout) {
    Err(_) => Ok(null),
    Ok(raw) => {
      let doc = raw.require(Map[Str, Any]) ?? {}
      let packets = map_get(doc, "packets").require(List[Any]) ?? []
      Ok(packet_bitrate_of(packets))
    }
  }
}

## Estimates audio bitrate from packet sizes when metadata omits it.
export proc probe_audio_br(path: Path, audio_ordinal: Int, sample_secs: Int) -> Result[Int?, Str] {
  let sampled = packet_bitrate(path, audio_ordinal, f"%+{sample_secs}", 15)?
  let sampled_value = sampled
  if sampled_value == null {
    return Ok(null)
  }
  if sampled_value >= 16000 {
    return Ok(sampled_value)
  }
  let full = packet_bitrate(path, audio_ordinal, null, 60)?
  let full_value = full
  if full_value != null and full_value != 0 {
    return Ok(full_value)
  }
  Ok(sampled_value)
}

## Fills missing stream bitrates from packet sizes and container bitrate.
export proc with_estimated_bitrates(path: Path, info: ProbeInfo) -> Result[ProbeInfo, Str] {
  var audio_values: List[Int] = []
  for ordinal in range(audio_streams(info).len()) {
    let value = audio_streams(info)[ordinal]
    var br = value.bit_rate
    if br == 0 {
      match probe_audio_br(path, ordinal, 8) {
        Ok(estimated) => {
          br = estimated ?? 0
        }
        Err(_) => {
          br = 0
        }
      }
    }
    audio_values += [br]
  }
  var audio_sum = 0
  for br in audio_values {
    audio_sum += br
  }
  var est_video_br = info.format.bit_rate - audio_sum
  if est_video_br < 0 {
    est_video_br = 0
  }
  let first = first_video(info)
  var audio_ordinal = 0
  var streams: List[ProbeStream] = []
  for value in info.streams {
    if value.codec_type == "audio" {
      let br = audio_values[audio_ordinal]
      audio_ordinal += 1
      if value.bit_rate == 0 and br != 0 {
        streams += [stream_with_bit_rate(value, br)]
      } else {
        streams += [value]
      }
    } else if first != null and value.index == first.index and value.bit_rate == 0 and est_video_br != 0 {
      streams += [stream_with_bit_rate(value, est_video_br)]
    } else {
      streams += [value]
    }
  }
  Ok(ProbeInfo(streams: streams, format: info.format, raw: info.raw))
}

## Full structured analysis of probed media.
export type Analysis = {
  error: Str?,
  video: VideoInfo?,
  video_flags: List[Str],
  audio: List[AudioInfo],
  audio_flags: List[Str],
  subs: List[Str],
  duration_min: Float,
  size_gb: Float,
}

## Analyzes already-probed media, filling missing bitrates as needed.
export proc analyze_info(path: Path, info: ProbeInfo) -> Result[Analysis, Str] {
  let data = with_estimated_bitrates(path, info)?
  let videos = video_streams(data)
  if videos.is_empty() {
    return Ok(Analysis(error: "no video stream", video: null, video_flags: [], audio: [], audio_flags: [], subs: [], duration_min: 0.0, size_gb: 0.0))
  }
  let first_analysis = analyze_video(videos[0])
  var audio_infos: List[AudioInfo] = []
  var audio_flags: List[Str] = []
  for value in audio_streams(data) {
    let analyzed = analyze_audio(value)
    audio_infos += [analyzed.info]
    audio_flags += analyzed.flags
  }
  var subs: List[Str] = []
  for value in subtitle_streams(data) {
    subs += [describe_sub(value)]
  }
  Ok(Analysis(
    error: null,
    video: first_analysis.info,
    video_flags: first_analysis.flags,
    audio: audio_infos,
    audio_flags: audio_flags,
    subs: subs,
    duration_min: round_dp(data.format.duration / 60.0, 1),
    size_gb: round_dp(data.format.size.float() / 1000000000.0, 2),
  ))
}

## Runs ffprobe and returns the parsed document.
export proc ffprobe_document(path: Path) -> Result[Map[Str, Any], Str] {
  var captured_stdout = ""
  var captured_stderr = ""
  var captured_code = 1
  match try run.capture --text --timeout=30s ffprobe -v quiet -print_format json -show_streams -show_format -show_chapters $path.display() {
    Ok(captured) => {
      captured_stdout = captured.stdout
      captured_stderr = captured.stderr
      captured_code = captured.status.exit_code() ?? 1
    }
    Err(_) => {}
  }
  if captured_code != 0 {
    let message = captured_stderr.trim()
    if message == "" {
      return Err("ffprobe failed")
    }
    return Err(message)
  }
  match json.decode(captured_stdout) {
    Ok(raw) => Ok(raw.require(Map[Str, Any]) ?? {}),
    Err(e) => Err(e.message),
  }
}

## Probes a media file into records.
export proc ffprobe(path: Path) -> Result[ProbeInfo, Str] {
  match ffprobe_document(path) {
    Ok(doc) => Ok(info_from_json(doc)),
    Err(e) => Err(e),
  }
}

## Full probe and analysis of a media file.
export proc analyze(path: Path) -> Analysis {
  match ffprobe(path) {
    Err(e) => Analysis(error: e, video: null, video_flags: [], audio: [], audio_flags: [], subs: [], duration_min: 0.0, size_gb: 0.0),
    Ok(info) => {
      match analyze_info(path, info) {
        Ok(result) => result,
        Err(e) => Analysis(error: e, video: null, video_flags: [], audio: [], audio_flags: [], subs: [], duration_min: 0.0, size_gb: 0.0),
      }
    }
  }
}
