use probe

proc doc_of(text: Str) -> Result[Map[Str, Any], Error] {
  let raw = json.decode(text)?
  raw.require(Map[Str, Any])
}

proc sample_info() -> Result[probe.ProbeInfo, Error] {
  let doc = doc_of("""{
    "streams": [
      {"index": 0, "codec_type": "video", "codec_name": "hevc", "profile": "Main 10", "width": 1920, "height": 1080, "pix_fmt": "yuv420p10le", "avg_frame_rate": "24000/1001", "r_frame_rate": "24000/1", "field_order": "progressive", "bit_rate": "8000000", "codec_tag_string": "[0][0][0][0]"},
      {"index": 1, "codec_type": "video", "codec_name": "mjpeg", "width": 500, "height": 500, "disposition": {"attached_pic": 1}, "tags": {"mimetype": "image/jpeg"}},
      {"index": 2, "codec_type": "audio", "codec_name": "aac", "channels": 2, "channel_layout": "stereo", "bit_rate": "160000", "tags": {"language": "eng"}},
      {"index": 3, "codec_type": "subtitle", "codec_name": "subrip", "tags": {"language": "fra"}}
    ],
    "format": {"duration": "3600.5", "size": "2000000000", "bit_rate": "4444444"}
  }""")?
  Ok(probe.info_from_json(doc))
}

test test_coercions {
  assert probe.to_int("42") == 42
  assert probe.to_int(42) == 42
  assert probe.to_int(42.9) == 42
  assert probe.to_int("12.5") == 0
  assert probe.to_int(null) == 0
  assert probe.to_float("1.5") == 1.5
  assert probe.to_float(2) == 2.0
  assert probe.to_str("x") == "x"
  assert probe.to_str(7) == "7"
  assert probe.to_str(null) == ""
}

test test_parse_fps {
  assert probe.parse_fps("25/1") == 25.0
  assert probe.parse_fps("0/0") == 0.0
  assert probe.parse_fps("garbage") == 0.0
  assert (probe.parse_fps("30000/1001") - 29.97002997002997).abs() < 0.000001
}

test test_info_from_json {
  let info = sample_info()?
  assert info.streams.len() == 4
  assert info.format.size == 2000000000
  assert info.format.duration == 3600.5
  let videos = probe.video_streams(info)
  assert videos.len() == 1
  let first = probe.first_video(info)
  assert first != null
  assert first.codec_name == "hevc"
  assert first.width == 1920
  assert probe.audio_streams(info).len() == 1
  assert probe.subtitle_streams(info).len() == 1
  assert probe.is_image_video_stream(info.streams[1])
  assert !probe.is_image_video_stream(info.streams[0])
  assert probe.stream_get(info.streams[0], "codec_tag_string") == "[0][0][0][0]"
  assert probe.stream_get(info.streams[0], "width") == 1920
}

test test_analyze_video {
  let info = sample_info()?
  let analyzed = probe.analyze_video(info.streams[0])
  assert analyzed.info.tier == "A"
  assert analyzed.info.codec == "H.265/HEVC"
  assert analyzed.info.fps == "23.976"
  assert analyzed.info.bit_depth == 10
  assert analyzed.info.br_mbps == 8.0
  assert analyzed.flags.is_empty()
  let unknown = probe.stream_from_json(doc_of("""{"codec_type": "video", "codec_name": "av3", "width": 640, "height": 480, "avg_frame_rate": "25/1", "bit_rate": "100000"}""")?)
  let unknown_analysis = probe.analyze_video(unknown)
  assert unknown_analysis.info.tier == "?"
  assert "unknown_codec:av3" in unknown_analysis.flags
  assert unknown_analysis.info.fps == "25"
}

test test_analyze_audio_and_subs {
  let info = sample_info()?
  let analyzed = probe.analyze_audio(info.streams[2])
  assert analyzed.info.tier == "A"
  assert analyzed.info.ch == "stereo"
  assert analyzed.info.br_kbps == 160
  assert analyzed.info.lang == "eng"
  assert analyzed.flags.is_empty()
  assert probe.describe_sub(info.streams[3]) == "fra (soft)"
  let mp3 = probe.stream_from_json(doc_of("""{"codec_type": "audio", "codec_name": "mp3", "channels": 2, "bit_rate": "32000"}""")?)
  let mp3_analysis = probe.analyze_audio(mp3)
  assert "mp3_audio" in mp3_analysis.flags
  assert "low_audio_br" in mp3_analysis.flags
  let dts = probe.stream_from_json(doc_of("""{"codec_type": "audio", "codec_name": "dts", "profile": "DTS-HD MA", "channels": 6, "bit_rate": "3000000"}""")?)
  let dts_analysis = probe.analyze_audio(dts)
  assert dts_analysis.info.tier == "L"
  assert dts_analysis.info.codec == "DTS-HD MA"
  assert dts_analysis.info.ch == "5.1"
}

test test_quality_score_and_targets {
  let info = sample_info()?
  let analyzed = probe.analyze_video(info.streams[0])
  let scored = probe.quality_score(analyzed.info, analyzed.flags)
  assert scored.score == 75
  assert probe.target_audio_bitrate(2, null) == "256k"
  assert probe.target_audio_bitrate(6, null) == "384k"
  assert probe.target_audio_bitrate(8, null) == "448k"
  assert probe.target_audio_bitrate(2, 128) == "128k"
  assert probe.target_audio_bitrate(2, 512) == "256k"
  assert probe.target_audio_bitrate(2, 0) == "256k"
  assert (probe.norm_bpp(0.1, 1920, 1080) - 0.1).abs() < 0.0000001
  assert (probe.norm_bpp(0.1, 1280, 720) - 0.0666666667).abs() < 0.000001
}

test test_packet_bitrate_of {
  let packets = json.decode("""[{"size": "1000", "duration_time": "0.02"}, {"size": "1000", "duration_time": "0.02"}]""")?.require(List[Any])?
  assert probe.packet_bitrate_of(packets) == 400000
  assert probe.packet_bitrate_of([]) == null
  let pts_only = json.decode("""[{"size": "500", "pts_time": "1.0"}, {"size": "500", "pts_time": "2.0"}]""")?.require(List[Any])?
  assert probe.packet_bitrate_of(pts_only) == 8000
}

test test_probe_audio_br_fixture {
  match probe.probe_audio_br(p"../../tests/movies/fixtures/generated/bloated-mpeg2.mkv", 0, 8) {
    Ok(br) => {
      assert br != null and br >= 69000 and br <= 73000
    },
    Err(_) => {
      assert false
    },
  }
}
