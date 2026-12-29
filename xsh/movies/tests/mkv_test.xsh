use mkv
use probe

proc plan_of(path: Path) -> mkv.Plan {
  match mkv.plan(path) {
    Ok(value) => value,
    Err(_) => {
      assert false
      mkv.Plan(report: mkv.Report(mp4: [], extract: [], block: []), issues: [])
    },
  }
}

proc info_of(text: Str) -> Result[probe.ProbeInfo, Error] {
  let raw = json.decode(text)?
  let doc = raw.require(Map[Str, Any])?
  Ok(probe.info_from_json(doc))
}

test test_eligible_mkv {
  let planned = plan_of(p"../../tests/movies/fixtures/generated/two-audio.mkv")
  assert planned.issues.is_empty()
  assert planned.report.mp4.len() == 3
  assert planned.report.extract.is_empty()
  assert planned.report.block.is_empty()
}

test test_unsupported_video_codec_blocked {
  let planned = plan_of(p"../../tests/movies/fixtures/generated/bloated-mpeg2.mkv")
  assert planned.issues.len() == 1
  assert "mpeg2video" in planned.issues[0]
  assert planned.report.block.len() == 1
}

test test_avfoundation_undecodable_video_blocked {
  let av1 = info_of("""{"streams": [{"index": 0, "codec_type": "video", "codec_name": "av1", "pix_fmt": "yuv420p"}], "format": {"format_name": "matroska,webm"}}""")?
  let av1_plan = mkv.classify(av1)
  assert av1_plan.issues == ["video codec AVFoundation cannot decode: av1"]
  assert av1_plan.report.block.len() == 1
  let vp9 = info_of("""{"streams": [{"index": 0, "codec_type": "video", "codec_name": "vp9", "pix_fmt": "yuv420p"}], "format": {"format_name": "matroska,webm"}}""")?
  let vp9_plan = mkv.classify(vp9)
  assert vp9_plan.issues == ["video codec AVFoundation cannot decode: vp9"]
  assert vp9_plan.report.block.len() == 1
}

test test_extractions_planned_and_sidecar_naming {
  let planned = plan_of(p"../../tests/movies/fixtures/generated/unsupported-streams.mkv")
  assert planned.issues.is_empty()
  assert planned.report.mp4.len() == 2
  assert planned.report.extract.len() == 2
  var saw_flac = false
  var saw_ass = false
  for entry in planned.report.extract {
    let name = mkv.sidecar_name("Test", entry.value, entry.ext)
    if entry.value.codec_name == "flac" {
      saw_flac = true
      assert name == "Test.s2.jpn.flac"
    }
    if entry.value.codec_name == "ass" {
      saw_ass = true
      assert name == "Test.s3.eng.ass"
    }
  }
  assert saw_flac and saw_ass
}

test test_non_mkv_container_rejected {
  let planned = plan_of(p"../../tests/movies/fixtures/generated/sdr-1280x720.mp4")
  assert planned.issues == ["not an MKV / WebM container"]
}

test test_missing_file_plan_errors {
  match mkv.plan(p"../../tests/movies/fixtures/generated/does-not-exist.mkv") {
    Ok(_) => {
      assert false
    },
    Err(_) => {}
  }
}

test test_dry_run_leaves_missing_dest_absent { |ctx|
  let dir = test.temp_dir(ctx, name: "mkv-dry")?
  let src = dir / "movie.mkv"
  src.write((p"../../tests/movies/fixtures/generated/two-audio.mkv").read_bytes()?)?
  let missing = dir / "no-such-dir"
  match mkv.remux(src, false, missing.display()) {
    Ok(code) => {
      assert code == 0
    },
    Err(_) => {
      assert false
    },
  }
  assert !(missing.is_dir() ?? false)
  assert src.is_file() ?? false
}

test test_apply_remux_and_extract { |ctx|
  let dir = test.temp_dir(ctx, name: "mkv-apply")?
  let src = dir / "unsupported-streams.mkv"
  src.write((p"../../tests/movies/fixtures/generated/unsupported-streams.mkv").read_bytes()?)?
  let dest = dir / "out"
  match mkv.remux(src, true, dest.display()) {
    Ok(code) => {
      assert code == 0
    },
    Err(message) => {
      assert false
    },
  }
  let mp4 = dest / "unsupported-streams.mp4"
  assert mp4.is_file() ?? false
  assert (mp4.is_file() ?? false) and (fs.stat(mp4)?).size > 0
  for name in ["unsupported-streams.s2.jpn.flac", "unsupported-streams.s3.eng.ass"] {
    let sidecar = dest / name
    assert sidecar.is_file() ?? false
    assert (fs.stat(sidecar)?).size > 0
  }
  assert src.is_file() ?? false
}

test test_existing_sidecar_prevents_publication { |ctx|
  let dir = test.temp_dir(ctx, name: "mkv-sidecar-exists")?
  let src = dir / "unsupported-streams.mkv"
  src.write((p"../../tests/movies/fixtures/generated/unsupported-streams.mkv").read_bytes()?)?
  let dest = dir / "out"
  dest.mkdir(parents: true)?
  let sidecar = dest / "unsupported-streams.s2.jpn.flac"
  sidecar.write(bytes.from_text("existing sidecar"))?
  match mkv.remux(src, true, dest.display()) {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert "sidecar already exists" in message
    },
  }
  assert sidecar.read_text()? == "existing sidecar"
  assert !((dest / "unsupported-streams.mp4").is_file() ?? false)
}

test test_fmt_size {
  assert mkv.fmt_size(500) == "0 KB"
  assert mkv.fmt_size(-1500) == "-2 KB"
  assert mkv.fmt_size(1500000) == "1.5 MB"
  assert mkv.fmt_size(2500000000) == "2.50 GB"
}
