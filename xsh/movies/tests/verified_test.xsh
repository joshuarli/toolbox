use probe
use publish
use quality
use verified

proc test_stream(codec_name: Str, profile: Str, pix_fmt: Str, field_order: Str, channel_layout: Str) -> probe.ProbeStream {
  probe.ProbeStream(
    index: 1,
    codec_type: "audio",
    codec_name: codec_name,
    profile: profile,
    width: 0,
    height: 0,
    pix_fmt: pix_fmt,
    bits_per_raw_sample: "",
    avg_frame_rate: "",
    r_frame_rate: "",
    field_order: field_order,
    bit_rate: 0,
    color_transfer: "",
    color_primaries: "",
    color_space: "",
    color_range: "",
    channels: 2,
    channel_layout: channel_layout,
    disposition: {},
    tags: {language: "eng"},
    raw: {},
  )
}

test test_provenance_status {
  let model = quality.ModelT(name: "vmaf_v0.6.1", path: null, hdr: false)
  match verified.provenance(verified.OPTIMIZE_POLICY_ID, model, "q62-scenes8x12") {
    Ok(rendered) => {
      assert rendered == "v2 policy=vmaf-95-90-savings-10 model=vmaf_v0.6.1 digest=builtin detail=q62-scenes8x12"
      assert verified.provenance_status(rendered, true, verified.OPTIMIZE_POLICY_ID) == "current"
      assert verified.provenance_status(rendered, true, verified.CONVERT_POLICY_ID) == "stale"
    }
    Err(_) => {
      assert false
    }
  }
  assert verified.provenance_status("vmaf-95-90-savings-10-v1", true, verified.OPTIMIZE_POLICY_ID) == "stale"
  assert verified.provenance_status("", true, verified.OPTIMIZE_POLICY_ID) == "absent"
  assert verified.provenance_status("", false, verified.OPTIMIZE_POLICY_ID) == "absent"
  assert verified.provenance_status("v9 policy=vmaf-95-90-savings-10", true, verified.OPTIMIZE_POLICY_ID) == "stale"
}

test test_remuxable_video {
  var hevc = test_stream("hevc", "Main 10", "yuv420p10le", "progressive", "")
  hevc.codec_type = "video"
  assert verified.remuxable_video(hevc)
  var interlaced = test_stream("hevc", "Main 10", "yuv420p10le", "tb", "")
  interlaced.codec_type = "video"
  assert !verified.remuxable_video(interlaced)
  var h264 = test_stream("h264", "High", "yuv420p", "progressive", "")
  h264.codec_type = "video"
  assert !verified.remuxable_video(h264)
  var eight_bit = test_stream("hevc", "Main 10", "yuv420p", "progressive", "")
  eight_bit.codec_type = "video"
  assert !verified.remuxable_video(eight_bit)
}

test test_validate_tracks_rejects_layout_change {
  let source = test_stream("aac", "LC", "", "", "stereo")
  let changed = test_stream("aac", "LC", "", "", "5.1")
  let same = test_stream("aac", "LC", "", "", "stereo")
  let unspecified = test_stream("aac", "LC", "", "", "")
  match verified.validate_tracks([verified.TrackExpect(source: source, codec: "aac")], [changed]) {
    Ok(_) => {
      assert false
    }
    Err(message) => {
      assert "channel layout" in message
    }
  }
  match verified.validate_tracks([verified.TrackExpect(source: source, codec: "aac")], [same]) {
    Ok(_) => {}
    Err(_) => {
      assert false
    }
  }
  match verified.validate_tracks([verified.TrackExpect(source: unspecified, codec: "aac")], [same]) {
    Ok(_) => {}
    Err(_) => {
      assert false
    }
  }
}

proc select_brew_ffmpeg() -> Str? {
  let candidates = ["/opt/homebrew/opt/ffmpeg/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "ffmpeg"]
  for candidate in candidates {
    let argv = [candidate, "-hide_banner", "-encoders"]
    match try run.capture --text @argv {
      Ok(captured) => {
        let out = captured.stdout
        if (captured.status.exit_code() ?? 1) == 0 and "libvmaf" in out and "hevc_videotoolbox" in out {
          return candidate
        }
      }
      Err(_) => {}
    }
  }
  null
}

proc av_offset_steps(ffmpeg: Str, dir: Path) -> Result[Unit, Str] {
  let first = dir / "first.mp4"
  var argv1 = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=24", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "2", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", first.display()]
  match quality.qrun(argv1) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let delayed = dir / "delayed.mp4"
  var argv2 = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=24", "-itsoffset", "0.5", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "2", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", delayed.display()]
  match quality.qrun(argv2) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let first_info = match probe.ffprobe(first) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let delayed_info = match probe.ffprobe(delayed) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let first_video = match probe.first_video(first_info) {
    null => {
      return Err("no first video")
    }
    value => value ?? first_info.streams[0],
  }
  let delayed_video = match probe.first_video(delayed_info) {
    null => {
      return Err("no delayed video")
    }
    value => value ?? delayed_info.streams[0],
  }
  let base = match verified.av_offset(ffmpeg, first_info, first, first_video.index) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let shifted = match verified.av_offset(ffmpeg, delayed_info, delayed, delayed_video.index) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  match base {
    null => {
      return Err("base offset missing")
    }
    value => {
      if quality.abs_float(value ?? 0.0) >= 0.05 {
        return Err("base offset not near zero")
      }
    }
  }
  match shifted {
    null => {
      return Err("shifted offset missing")
    }
    value => {
      if quality.abs_float((value ?? 0.0) - (base ?? 0.0)) <= 0.05 {
        return Err("shift not detected")
      }
    }
  }
  Ok(())
}

test test_av_offset_detects_shift { |ctx|
  let ffmpeg_opt = select_brew_ffmpeg()
  match ffmpeg_opt {
    null => {
      return
    }
    value => {}
  }
  let dir = test.temp_dir(ctx, name: "av-offset")?
  match av_offset_steps(ffmpeg_opt ?? "ffmpeg", dir) {
    Ok(_) => {}
    Err(_) => {
      assert false
    }
  }
}

proc optimize_steps(ffmpeg: Str, dir: Path) -> Result[Unit, Str] {
  let source = dir / "bloated.mp4"
  let fixture = p"../../tests/movies/fixtures/generated/bloated-mpeg2.mkv"
  match quality.qrun([ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y", "-i", fixture.display(), "-map", "0", "-c", "copy", source.display()]) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let original_size = match fs.stat(source) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  let swift_source = p"hardware_decode.swift"
  match verified.process_file(ffmpeg, source, dir, swift_source, true, true) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let movie = match verified.read_movie(source) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if !movie.delivery {
    return Err("not delivery")
  }
  let tag = verified.optimizer_tag(movie)
  if verified.provenance_status(tag.text, tag.present, verified.OPTIMIZE_POLICY_ID) != "current" {
    return Err("marker not current")
  }
  let new_size = match fs.stat(source) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  if !quality.accepts_size(original_size, new_size) {
    return Err("not smaller")
  }
  let identity_before = match publish.source_identity(source) {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    }
  }
  match verified.process_file(ffmpeg, source, dir, swift_source, true, true) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let identity_after = match publish.source_identity(source) {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    }
  }
  if identity_before != identity_after {
    return Err("identity changed on rerun")
  }
  Ok(())
}

test test_optimize_actual_video_in_place_is_idempotent { |ctx|
  let ffmpeg_opt = select_brew_ffmpeg()
  match ffmpeg_opt {
    null => {
      return
    }
    value => {}
  }
  let dir = test.temp_dir(ctx, name: "verified-optimize")?
  match optimize_steps(ffmpeg_opt ?? "ffmpeg", dir) {
    Ok(_) => {}
    Err(message) => {
      print f"optimize_steps err={message}"
      assert false
    }
  }
}
