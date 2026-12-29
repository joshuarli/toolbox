use merge
use probe

proc info_of(text: Str) -> Result[probe.ProbeInfo, Error] {
  let raw = json.decode(text)?
  let doc = raw.require(Map[Str, Any])?
  Ok(probe.info_from_json(doc))
}

test test_detect_language {
  assert merge.detect_language(p"movie.en.srt") == "eng"
  assert merge.detect_language(p"movie.eng.srt") == "eng"
  assert merge.detect_language(p"movie.zh-Hans.srt") == "zho"
  assert merge.detect_language(p"movie.EN.srt") == "eng"
  assert merge.detect_language(p"movie.srt") == null
  assert merge.detect_language(p"movie.xyz.srt") == null
}

test test_charset_remap {
  assert merge.charset_remap("iso-8859-1") == "ISO-8859-1"
  assert merge.charset_remap("windows-1252") == "CP1252"
  assert merge.charset_remap("shift_jis") == "SHIFT_JIS"
  assert merge.charset_remap("utf-16") == "UTF-16"
}

test test_avfoundation_refusal {
  let hevc = info_of("""{"streams": [{"index": 0, "codec_type": "video", "codec_name": "hevc"}], "format": {}}""")?
  assert merge.avfoundation_refusal(hevc) == null
  let av1 = info_of("""{"streams": [{"index": 0, "codec_type": "video", "codec_name": "av1"}], "format": {}}""")?
  assert merge.avfoundation_refusal(av1) == "av1"
  let audio_only = info_of("""{"streams": [{"index": 0, "codec_type": "audio", "codec_name": "aac"}], "format": {}}""")?
  assert merge.avfoundation_refusal(audio_only) == "no video track"
}

test test_find_srt_pairs { |ctx|
  let dir = test.temp_dir(ctx, name: "merge-pairs")?
  (dir / "film.mp4").write(bytes.from_text("v"))?
  (dir / "film.srt").write(bytes.from_text("s"))?
  (dir / "film.en.srt").write(bytes.from_text("s"))?
  (dir / "other.mkv").write(bytes.from_text("v"))?
  (dir / "other.fr.srt").write(bytes.from_text("s"))?
  (dir / "lone.srt").write(bytes.from_text("s"))?
  let pairs = merge.find_srt_pairs(dir)?
  assert pairs.len() == 3
  assert pairs[0].srt.name == "film.en.srt"
  assert pairs[0].video.name == "film.mp4"
  assert pairs[1].srt.name == "film.srt"
  assert pairs[2].video.name == "other.mkv"
}

test test_merge_one_adds_mov_text_subtitle { |ctx|
  let dir = test.temp_dir(ctx, name: "merge-one")?
  let video = dir / "film.mp4"
  video.write((p"../../tests/movies/fixtures/generated/sdr-1280x720.mp4").read_bytes()?)?
  let srt = dir / "film.srt"
  srt.write(bytes.from_text("1\n00:00:00,000 --> 00:00:00,900\nHello\n"))?
  assert merge.merge_one(video, srt, null)
  assert srt.is_file() ?? false
  var subs: List[probe.ProbeStream] = []
  match probe.ffprobe(video) {
    Ok(info) => {
      subs = probe.subtitle_streams(info)
    },
    Err(_) => {
      assert false
    },
  }
  assert subs.len() == 1
  assert subs[0].codec_name == "mov_text"
}

test test_merge_one_refuses_empty_srt { |ctx|
  let dir = test.temp_dir(ctx, name: "merge-empty")?
  let video = dir / "film.mp4"
  video.write((p"../../tests/movies/fixtures/generated/sdr-1280x720.mp4").read_bytes()?)?
  let before = video.read_bytes()?
  let srt = dir / "film.srt"
  srt.write(bytes.from_text(""))?
  assert !merge.merge_one(video, srt, null)
  assert video.read_bytes()? == before
}

test test_merge_all_rejects_non_directory { |ctx|
  let dir = test.temp_dir(ctx, name: "merge-nodir")?
  match merge.merge_all(dir / "absent") {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message.starts_with("Error: not a directory:")
    },
  }
}
