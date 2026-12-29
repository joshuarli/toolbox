use probe
use scan

proc mk_result(video_flags: List[Str], audio_flags: List[Str]) -> scan.ScanResult {
  scan.ScanResult(
    name: "x.mkv",
    analysis: probe.Analysis(
      error: null,
      video: null,
      video_flags: video_flags,
      audio: [],
      audio_flags: audio_flags,
      subs: [],
      duration_min: 0.0,
      size_gb: 0.0,
    ),
  )
}

test test_quality_score_coloring_matches_skip_policy {
  assert scan.red() in scan.color_quality_score(71)
  assert scan.yellow() in scan.color_quality_score(72)
  assert scan.green() in scan.color_quality_score(80)
  assert scan.dim() in scan.color_quality_score(0)
}

test test_flag_severity_weights {
  assert scan.flag_severity(mk_result(["old_codec"], [])) == 8
  assert scan.flag_severity(mk_result(["thin"], ["mp3_audio"])) == 6
  assert scan.flag_severity(mk_result(["unknown_thing"], [])) == 0
  assert scan.flag_severity(mk_result([], [])) == 0
}

test test_render_flag_styles {
  let thin = scan.render_flag("thin:0.004")
  assert "[THIN:0.004]" in thin
  assert scan.yellow() in thin
  let custom = scan.render_flag("mystery:detail")
  assert "[MYSTERY:DETAIL]" in custom
}

test test_collect_files_explicit_and_dir { |ctx|
  let dir = test.temp_dir(ctx, name: "scan-collect")?
  let a = dir / "b.mkv"
  let b = dir / "a.mp4"
  let other = dir / "notes.txt"
  a.write(bytes.from_text("x"))?
  b.write(bytes.from_text("x"))?
  other.write(bytes.from_text("x"))?
  let explicit = scan.collect_files([b])?
  assert explicit == [b]
  let walked = scan.collect_files([dir])?
  assert walked.len() == 2
  assert walked[0].name == "a.mp4"
  assert walked[1].name == "b.mkv"
  let deduped = scan.collect_files([b, b])?
  assert deduped.len() == 1
  let non_video = scan.collect_files([other])?
  assert non_video.is_empty()
  let missing = scan.collect_files([dir / "absent.mkv"])?
  assert missing.is_empty()
}

test test_color_bpp_zones {
  assert scan.color_bpp(0.0, "A", 1920, 1080).starts_with(scan.dim())
  let healthy = scan.color_bpp(0.05, "A", 1920, 1080)
  assert healthy.starts_with(scan.green())
  let bloated = scan.color_bpp(0.6, "A", 640, 360)
  assert bloated.starts_with(scan.red())
  assert scan.color_bpp(0.05, "?", 1920, 1080) == f"BPP {0.05.format(precision: 4)}"
}
