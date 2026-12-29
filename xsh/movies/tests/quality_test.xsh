use probe
use quality

test test_fidelity_from_frames {
  var frames: List[Float] = []
  var v = 50.0
  while v <= 69.0 {
    frames += [v]
    v += 1.0
  }
  let fidelity = quality.fidelity_from_frames(frames)
  match fidelity {
    Ok(value) => {
      assert value.mean == 59.5
      assert value.fifth_percentile == 50.0
      assert !quality.fidelity_qualifies(value)
    }
    Err(_) => {
      assert false
    },
  }
  match quality.fidelity_from_frames([]) {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message == "VMAF did not produce finite frame scores"
    },
  }
  assert quality.accepts_size(1000, 900)
  assert !quality.accepts_size(1000, 901)
  assert quality.within_growth_ceiling(1000, 3000)
  assert !quality.within_growth_ceiling(1000, 3001)
}

test test_scenes_windows {
  let pair = quality.scenes(3600.0, 24.0, 0.5)
  match pair {
    Ok(value) => {
      assert value.search.len() == 8
      assert value.holdout.len() == 8
      assert value.search[0].frames == 12
      assert value.search[0].start == 112.25
      assert value.holdout[0].start > value.search[0].start
      assert value.search[1].start > value.holdout[0].start
    }
    Err(_) => {
      assert false
    },
  }
  match quality.scenes(0.1, 24.0, 0.5) {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message == "not enough frames for disjoint quality samples"
    },
  }
}

test test_color_args_skip_unspecified {
  let doc = (p"../../tests/movies/fixtures/generated/two-audio.mkv")
  let info = probe.ffprobe(doc)
  match info {
    Ok(value) => {
      let video = probe.first_video(value)
      match video {
        null => {
          assert false
        },
        found => {
          let vid = found ?? value.streams[0]
          assert quality.video_filter(vid, "yuv420p10le") == "format=yuv420p10le"
          assert !quality.deinterlace(vid)
        }
      }
    }
    Err(_) => {
      assert false
    },
  }
}

proc select_test_ffmpeg() -> Str? {
  let candidates = ["/opt/homebrew/opt/ffmpeg/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "ffmpeg"]
  for candidate in candidates {
    let argv = [candidate, "-hide_banner", "-filters"]
    match try run.capture --text @argv {
      Ok(captured) => {
        if (captured.status.exit_code() ?? 1) == 0 and "libvmaf" in captured.stdout and "showinfo" in captured.stdout {
          return candidate
        }
      }
      Err(_) => {}
    }
  }
  null
}

proc reel_steps(ffmpeg: Str, dir: Path) -> Result[Unit, Str] {
  let source = p"../../tests/movies/fixtures/generated/bloated-mpeg2.mkv"
  let info = match probe.ffprobe(source) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let video = match probe.first_video(info) {
    null => {
      return Err("no video")
    }
    value => value ?? info.streams[0],
  }
  let windows = [quality.Scene(start: 0.0, frames: 3)]
  let reference = match quality.reel(ffmpeg, source, video, windows, dir, "reference") {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if reference.timestamps.len() != 3 {
    return Err("reel timestamps")
  }
  let model = match quality.model_select(video) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  let candidate = match quality.encode_candidate(ffmpeg, reference, dir, 62, []) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if candidate.size <= 0 {
    return Err("candidate size")
  }
  let fidelity = match quality.evaluate_candidate(ffmpeg, reference, model, candidate) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if fidelity.mean <= 0.0 {
    return Err("fidelity mean")
  }
  let compared = match quality.compare_samples(ffmpeg, source, video, source, video, info.format.duration, dir) {
    Ok(value) => value,
    Err(message) => {
      return Err(message)
    }
  }
  if compared.frames <= 0 {
    return Err("compare frames")
  }
  if compared.fidelity.mean < 99.0 {
    return Err("compare identity fidelity")
  }
  Ok(())
}

test test_reel_candidate_and_compare { |ctx|
  let ffmpeg_opt = select_test_ffmpeg()
  match ffmpeg_opt {
    null => {
      return
    }
    value => {}
  }
  let ffmpeg = ffmpeg_opt ?? "ffmpeg"
  let dir = test.temp_dir(ctx, name: "quality-reel")?
  match reel_steps(ffmpeg, dir) {
    Ok(_) => {}
    Err(_) => {
      assert false
    }
  }
}
