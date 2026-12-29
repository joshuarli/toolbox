use crop
use encode
use probe
use quality
use verified

test test_fmt_size {
  assert encode.fmt_size(500) == "500 B"
  assert encode.fmt_size(1500) == "2 KB"
  assert encode.fmt_size(1500000) == "1.5 MB"
  assert encode.fmt_size(2500000000) == "2.50 GB"
}

proc sample_info(doc_text: Str) -> probe.ProbeInfo {
  let doc = (json.decode(doc_text) ?? {}).require(Map[Str, Any]) ?? {}
  probe.info_from_json(doc)
}

test test_expected_geometry_applies_crop_and_scale {
  let info = sample_info("{\"streams\": [{\"index\": 0, \"codec_type\": \"video\", \"codec_name\": \"h264\", \"width\": 1920, \"height\": 1080}], \"format\": {\"duration\": \"10\"}}")
  let task = encode.EncodeTask(
    src: p"film.mp4",
    dst: p"film-out.mp4",
    info: info,
    duration: 10.0,
    audio_streams: [],
    subtitle_streams: [],
    crop_rect: crop.CropRect(width: 1280, height: 720, x: 10, y: 10),
    src_identity: null,
    selection_explicit: false,
  )
  let preset = encode.preset_or_empty("hq-720")
  match encode.expected_geometry(task, preset) {
    null => {
      assert false
    }
    value => {
      let geometry = value ?? encode.GeometryT(width: 0, height: 0)
      assert geometry.width == 1280
      assert geometry.height == 720
    }
  }
  let uncropped = encode.EncodeTask(src: p"film.mp4", dst: p"film-out.mp4", info: info, duration: 10.0, audio_streams: [], subtitle_streams: [], crop_rect: null, src_identity: null, selection_explicit: false)
  match encode.expected_geometry(uncropped, preset) {
    null => {
      assert false
    }
    value => {
      let geometry = value ?? encode.GeometryT(width: 0, height: 0)
      assert geometry.width == 1280
      assert geometry.height == 720
    }
  }
}

test test_destructive_preflight_refuses_unsupported_subs {
  let info = sample_info("{\"streams\": [{\"index\": 0, \"codec_type\": \"video\", \"codec_name\": \"h264\", \"width\": 320, \"height\": 240}, {\"index\": 1, \"codec_type\": \"subtitle\", \"codec_name\": \"hdmv_pgs_subtitle\", \"tags\": {\"language\": \"eng\"}}], \"format\": {\"duration\": \"10\"}}")
  match encode.destructive_preflight_reason(info, false) {
    null => {
      assert false
    }
    value => {
      assert "hdmv_pgs_subtitle" in (value ?? "")
      assert "refusing to discard" in (value ?? "")
    }
  }
  match encode.destructive_preflight_reason(info, true) {
    null => {}
    value => {
      assert false
    }
  }
}

test test_select_tracks_noninteractive_defaults {
  if unix.isatty() {
    return
  }
  let info = sample_info("{\"streams\": [{\"index\": 0, \"codec_type\": \"video\", \"codec_name\": \"h264\", \"width\": 320, \"height\": 240}, {\"index\": 1, \"codec_type\": \"audio\", \"codec_name\": \"aac\", \"profile\": \"LC\", \"channels\": 2, \"tags\": {\"language\": \"eng\"}}, {\"index\": 2, \"codec_type\": \"audio\", \"codec_name\": \"ac3\", \"channels\": 6, \"tags\": {\"language\": \"jpn\"}}, {\"index\": 3, \"codec_type\": \"subtitle\", \"codec_name\": \"subrip\", \"tags\": {\"language\": \"eng\"}}, {\"index\": 4, \"codec_type\": \"subtitle\", \"codec_name\": \"mov_text\", \"tags\": {\"language\": \"fra\"}}], \"format\": {\"duration\": \"10\"}}")
  let selection = encode.select_tracks(info, false)
  assert selection.audio.len() == 1
  assert selection.audio[0].codec_name == "aac"
  assert selection.subtitles.len() == 1
  assert selection.subtitles[0].codec_name == "subrip"
  let preserved = encode.select_tracks(info, true)
  assert preserved.audio.len() == 2
  assert preserved.subtitles.len() == 2
}

proc select_encode_ffmpeg() -> Str? {
  let candidates = ["/opt/homebrew/opt/ffmpeg/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "ffmpeg"]
  for candidate in candidates {
    let argv = [candidate, "-hide_banner", "-encoders"]
    match try run.capture --text @argv {
      Ok(captured) => {
        let out = captured.stdout
        if (captured.status.exit_code() ?? 1) == 0 and "hevc_videotoolbox" in out and "libvmaf" in out {
          return candidate
        }
      }
      Err(_) => {}
    }
  }
  null
}

proc have_videotoolbox() -> Bool {
  match select_encode_ffmpeg() {
    null => false,
    value => true,
  }
}

proc run_encode_args(dir: Path, src: Path, preset: Str, delete_source: Bool, in_place: Bool) -> Result[Int, Str] {
  let args = encode.EncodeArgs(
    preset: preset,
    paths: [src],
    hdr_policy: "abort",
    assume_yes: false,
    no_crop: true,
    delete_source: delete_source,
    in_place: in_place,
    tmp_dir: null,
    progress_mode: "plain",
  )
  encode.run_from_args(args)
}

proc plain_steps(dir: Path) -> Result[Unit, Str] {
  let src = dir / "bloated-mpeg2.mkv"
  match src.write((p"../../tests/movies/fixtures/generated/bloated-mpeg2.mkv").read_bytes() ?? bytes.from_text("")) {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    }
  }
  match run_encode_args(dir, src, "hq", false, false) {
    Ok(code) => {
      if code != 0 {
        return Err("plain encode failed")
      }
    }
    Err(message) => {
      return Err(message)
    }
  }
  let output = dir / "bloated-mpeg2-encoded-hq.mp4"
  if !(output.is_file() ?? false) {
    return Err("output missing")
  }
  let info = match probe.ffprobe(output) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  match probe.first_video(info) {
    null => {
      return Err("no video")
    }
    value => {
      if (value ?? info.streams[0]).codec_name != "hevc" {
        return Err("not hevc")
      }
    }
  }
  Ok(())
}

test test_plain_encode_bloated { |ctx|
  if !have_videotoolbox() {
    return
  }
  let dir = test.temp_dir(ctx, name: "encode-plain")?
  match plain_steps(dir) {
    Ok(_) => {}
    Err(message) => {
      print f"plain_steps err={message}"
      assert false
    }
  }
}

proc delete_steps(dir: Path) -> Result[Unit, Str] {
  let src = dir / "french-sub.mkv"
  match src.write((p"../../tests/movies/fixtures/generated/french-sub-two-audio.mkv").read_bytes() ?? bytes.from_text("")) {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    }
  }
  match run_encode_args(dir, src, "uhq", true, false) {
    Ok(code) => {
      if code != 0 {
        return Err("delete encode failed")
      }
    }
    Err(message) => {
      return Err(message)
    }
  }
  if src.is_file() ?? false {
    return Err("source kept")
  }
  let output = dir / "french-sub-encoded-uhq.mp4"
  if !(output.is_file() ?? false) {
    return Err("output missing")
  }
  let info = match probe.ffprobe(output) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  var has_eng_audio = false
  var has_jpn_audio = false
  var has_fra_sub = false
  for stream_value in info.streams {
    let language = verified.language(stream_value)
    if stream_value.codec_type == "audio" and language == "eng" {
      has_eng_audio = true
    }
    if stream_value.codec_type == "audio" and language == "jpn" {
      has_jpn_audio = true
    }
    if stream_value.codec_type == "subtitle" and language == "fra" {
      has_fra_sub = true
    }
  }
  if !has_eng_audio or !has_jpn_audio or !has_fra_sub {
    return Err("track lanes missing")
  }
  Ok(())
}

test test_delete_preserves_supported_tracks { |ctx|
  if !have_videotoolbox() {
    return
  }
  let dir = test.temp_dir(ctx, name: "encode-delete")?
  match delete_steps(dir) {
    Ok(_) => {}
    Err(message) => {
      print f"delete_steps err={message}"
      assert false
    }
  }
}

proc refuse_steps(dir: Path) -> Result[Unit, Str] {
  let src = dir / "unsupported.mkv"
  match src.write((p"../../tests/movies/fixtures/generated/unsupported-streams.mkv").read_bytes() ?? bytes.from_text("")) {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    }
  }
  match run_encode_args(dir, src, "hq", true, false) {
    Ok(_) => {
      return Err("expected refusal")
    }
    Err(_) => {}
  }
  if !(src.is_file() ?? false) {
    return Err("source gone")
  }
  if (dir / "unsupported-encoded-hq.mp4").is_file() ?? false {
    return Err("output written")
  }
  Ok(())
}

test test_delete_refuses_unsupported_subtitle_codecs { |ctx|
  if !have_videotoolbox() {
    return
  }
  let dir = test.temp_dir(ctx, name: "encode-refuse")?
  match refuse_steps(dir) {
    Ok(_) => {}
    Err(message) => {
      print f"refuse_steps err={message}"
      assert false
    }
  }
}

proc in_place_steps(dir: Path) -> Result[Unit, Str] {
  let ffmpeg = select_encode_ffmpeg() ?? "ffmpeg"
  let fixture = p"../../tests/movies/fixtures/generated/bloated-mpeg2.mkv"
  let src = dir / "bloated.mp4"
  match quality.qrun([ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y", "-i", fixture.display(), "-map", "0", "-c", "copy", src.display()]) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let before = match fs.stat(src) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  match run_encode_args(dir, src, "hq", false, true) {
    Ok(code) => {
      if code != 0 {
        return Err("in-place encode failed")
      }
    }
    Err(message) => {
      return Err(message)
    }
  }
  let info = match probe.ffprobe(src) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  match probe.first_video(info) {
    null => {
      return Err("no video")
    }
    value => {
      if (value ?? info.streams[0]).codec_name != "hevc" {
        return Err("not hevc")
      }
    }
  }
  let after = match fs.stat(src) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  if !quality.accepts_size(before, after) {
    return Err("not 10% smaller")
  }
  Ok(())
}

test test_in_place_replaces_mp4 { |ctx|
  if !have_videotoolbox() {
    return
  }
  let dir = test.temp_dir(ctx, name: "encode-inplace")?
  match in_place_steps(dir) {
    Ok(_) => {}
    Err(message) => {
      print f"in_place_steps err={message}"
      assert false
    }
  }
}
