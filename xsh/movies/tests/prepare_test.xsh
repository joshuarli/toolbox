use prepare
use probe
use quality
use verified

test test_srt_language_matching {
  assert prepare.srt_language("Film.2014", "Film.2014") == "und"
  assert prepare.srt_language("Film.2014", "Film.2014.en") == "eng"
  assert prepare.srt_language("Film.2014", "Film.2014.pt-BR.forced") == "por"
  match prepare.srt_language("Film.2014", "Film.2014.2015") {
    null => {}
    value => {
      assert false
    }
  }
  match prepare.srt_language("Film", "Film.srt") {
    null => {}
    value => {
      assert false
    }
  }
}

const SRT_TEXT: Str = "1\n00:00:00,500 --> 00:00:01,000\nOlá\n\n2\n00:00:01,500 --> 00:00:02,500\nTwo\nlines\n"

proc make_movie(ffmpeg: Str, path: Path, crf: Int) -> Result[Unit, Str] {
  match quality.qrun([ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-y", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24", "-f", "lavfi", "-i", "sine=frequency=440", "-t", "4", "-c:v", "libx264", "-crf", f"{crf}", "-pix_fmt", "yuv420p", "-c:a", "aac", path.display()]) {
    Ok(_) => Ok(()),
    Err(message) => Err(message),
  }
}

proc shrink_steps(dir: Path) -> Result[Unit, Str] {
  let ffmpeg = match prepare.select_ffmpeg("hevc_videotoolbox") {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let source = dir / "film (1080p).mkv"
  match make_movie(ffmpeg, source, 4) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  let srt = dir / "film (1080p).srt"
  match srt.write(SRT_TEXT) {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    }
  }
  match prepare.prepare_paths_cmd([dir], p"hardware_decode.swift", false) {
    Ok(code) => {
      if code != 0 {
        return Err("prepare failed")
      }
    }
    Err(message) => {
      return Err(message)
    }
  }
  let output_path = dir / "film (1080p).mp4"
  let output = match verified.read_movie(output_path) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if output.video.codec_name != "hevc" {
    return Err("output not hevc")
  }
  if !prepare.ready(output) {
    return Err("output not ready")
  }
  let source_size = match fs.stat(source) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  let output_size = match fs.stat(output_path) {
    Ok(st) => st.size,
    Err(e) => {
      return Err(e.message)
    }
  }
  if output_size * 10 > source_size * 9 {
    return Err("output not 10% smaller")
  }
  let subs = probe.subtitle_streams(output.info)
  if subs.len() != 1 or subs[0].codec_name != "mov_text" {
    return Err("subtitle track missing")
  }
  match prep_dir_names(dir) {
    Ok(before) => {
      match prepare.prepare_paths_cmd([dir], p"hardware_decode.swift", false) {
        Ok(_) => {}
        Err(message) => {
          return Err(message)
        }
      }
      match prep_dir_names(dir) {
        Ok(after) => {
          if before != after {
            return Err("rerun changed directory")
          }
        }
        Err(message) => {
          return Err(message)
        }
      }
    }
    Err(message) => {
      return Err(message)
    }
  }
  Ok(())
}

proc prep_dir_names(dir: Path) -> Result[List[Str], Str] {
  var names: List[Str] = []
  for entry in quality.list_children(dir) {
    names += [entry.name]
  }
  Ok(names)
}

test test_directory_merges_srt_and_shrinks_once { |ctx|
  match prepare.select_ffmpeg("hevc_videotoolbox") {
    Err(_) => {
      return
    }
    Ok(_) => {}
  }
  let dir = test.temp_dir(ctx, name: "prepare-shrink")?
  match shrink_steps(dir) {
    Ok(_) => {}
    Err(message) => {
      print f"shrink_steps err={message}"
      assert false
    }
  }
}

proc copy_steps(dir: Path) -> Result[Unit, Str] {
  let ffmpeg = match prepare.select_ffmpeg("hevc_videotoolbox") {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let source = dir / "film.mkv"
  match make_movie(ffmpeg, source, 40) {
    Ok(_) => {}
    Err(message) => {
      return Err(message)
    }
  }
  match (dir / "film.en.srt").write(SRT_TEXT) {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    }
  }
  match prepare.prepare_paths_cmd([source], p"hardware_decode.swift", false) {
    Ok(code) => {
      if code != 0 {
        return Err("prepare failed")
      }
    }
    Err(message) => {
      return Err(message)
    }
  }
  let output_path = dir / "film.mp4"
  let output = match verified.read_movie(output_path) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if output.video.codec_name != "h264" {
    return Err("output not copied h264")
  }
  let subs = probe.subtitle_streams(output.info)
  if subs.len() != 1 or verified.language(subs[0]) != "eng" {
    return Err("subtitle language")
  }
  let source_movie = match verified.read_movie(source) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let source_packets = match prepare.packets(ffmpeg, source, source_movie.video.index) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let output_packets = match prepare.packets(ffmpeg, output_path, output.video.index) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if source_packets.len() != output_packets.len() {
    return Err("packet count changed")
  }
  var i = 0
  while i < source_packets.len() {
    if source_packets[i].size != output_packets[i].size {
      return Err("packet sizes changed")
    }
    i += 1
  }
  Ok(())
}

test test_tight_h264_is_copied_with_subtitles { |ctx|
  match prepare.select_ffmpeg("hevc_videotoolbox") {
    Err(_) => {
      return
    }
    Ok(_) => {}
  }
  let dir = test.temp_dir(ctx, name: "prepare-copy")?
  match copy_steps(dir) {
    Ok(_) => {}
    Err(message) => {
      print f"copy_steps err={message}"
      assert false
    }
  }
}

proc color_movie(range_value: Str) -> verified.MovieT {
  let range_field = if range_value == "" { "" } else { f", \"color_range\": \"{range_value}\"" }
  let doc = (json.decode(f"{{\"streams\": [{{\"index\": 0, \"codec_type\": \"video\", \"codec_name\": \"h264\", \"avg_frame_rate\": \"24/1\"{range_field}}}], \"format\": {{\"duration\": \"2\"}}}}") ?? {}).require(Map[Str, Any]) ?? {}
  let info = probe.info_from_json(doc)
  let video = probe.first_video(info) ?? info.streams[0]
  verified.MovieT(path: p"film.mp4", info: info, video: video, duration: 2.0, delivery_video: false, delivery: false)
}

test test_lost_full_range_tag_is_rejected {
  match verified.validate_preserved("ffmpeg", color_movie("pc"), color_movie(""), p".", p"hardware_decode.swift") {
    Ok(_) => {
      assert false
    }
    Err(message) => {
      assert "color" in message
    }
  }
}
