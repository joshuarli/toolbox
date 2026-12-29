use loudnorm
use probe

proc info_of(text: Str) -> Result[probe.ProbeInfo, Error] {
  let raw = json.decode(text)?
  let doc = raw.require(Map[Str, Any])?
  Ok(probe.info_from_json(doc))
}

test test_measurement_values_from_valid_json {
  let values = match loudnorm.measurement_values("metadata\n{\"input_i\": \"-20.0\", \"input_tp\": \"-25.0\"}\n", "source.mkv") {
    Ok(value) => value,
    Err(_) => []
  }
  assert values.len() == 2
  assert values[0] == -20.0 and values[1] == -25.0
  assert loudnorm.gain_db(values[0], values[1]) == 4.0
}

test test_measurement_attenuates_to_true_peak_ceiling {
  let values = match loudnorm.measurement_values("{\"input_i\": \"-20.0\", \"input_tp\": \"-2.0\"}", "source.mkv") {
    Ok(value) => value,
    Err(_) => []
  }
  assert loudnorm.gain_db(values[0], values[1]) == 0.5
}

test test_measurement_values_reject_invalid {
  match loudnorm.measurement_values("no measurement JSON", "source.mkv") {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message == "ffmpeg did not return loudness measurement JSON for source.mkv"
    },
  }
  match loudnorm.measurement_values("{\"input_i\": \"-18.0\"}", "source.mkv") {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message == "ffmpeg returned invalid loudness measurement JSON for source.mkv"
    },
  }
  match loudnorm.measurement_values("{\"input_i\": \"nan\", \"input_tp\": \"-10.0\"}", "source.mkv") {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message == "ffmpeg returned non-finite loudness measurement values for source.mkv"
    },
  }
}

test test_measure_gain_reads_tone_fixture {
  let measured = loudnorm.measure_gain(p"fixtures/generated/tone-1khz.wav")
  match measured {
    Ok(values) => {
      assert values[0] >= 4.9 and values[0] <= 5.2
      assert values[1] >= -21.2 and values[1] <= -20.9
      assert values[2] >= -18.2 and values[2] <= -17.9
    },
    Err(_) => {
      assert false
    },
  }
}

test test_build_cmd_volume_filter {
  let info = info_of("""{"streams": [{"index": 0, "codec_type": "video", "codec_name": "hevc"}, {"index": 1, "codec_type": "audio", "codec_name": "aac", "channels": 2, "bit_rate": "128000"}], "format": {"duration": "5.0"}}""")?
  match loudnorm.build_cmd(p"quiet.mka", p"out.mka", info, 45.05, .Native) {
    Ok(argv) => {
      assert "aac" in argv
      assert !("aac_at" in argv)
    },
    Err(_) => { assert false },
  }
  match loudnorm.build_cmd(p"quiet.mka", p"out.mka", info, 45.05, .AudioToolbox) {
    Ok(argv) => {
      assert "volume=45.05dB" in argv
      assert "-c:a:0" in argv
      assert "aac_at" in argv
      assert "128k" in argv
    },
    Err(_) => {
      assert false
    },
  }
}

test test_normalize_tone_reaches_target { |ctx|
  let dir = test.temp_dir(ctx, name: "loudnorm-tone")?
  let src = dir / "tone-1khz.wav"
  src.write((p"fixtures/generated/tone-1khz.wav").read_bytes()?)?
  match loudnorm.normalize(src) {
    Ok(code) => {
      assert code == 0
    },
    Err(_) => {
      assert false
    },
  }
  let dst = dir / "tone-1khz-loudnorm.wav"
  assert dst.is_file() ?? false
  match probe.ffprobe(dst) {
    Ok(info) => {
      assert !probe.audio_streams(info).is_empty()
    },
    Err(_) => {
      assert false
    },
  }
}

test test_normalize_refuses_undecodable_video { |ctx|
  let dir = test.temp_dir(ctx, name: "loudnorm-refuse")?
  let src = dir / "bloated-mpeg2.mkv"
  src.write((p"fixtures/generated/bloated-mpeg2.mkv").read_bytes()?)?
  match loudnorm.normalize(src) {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert "mpeg2video video cannot be played by AVFoundation" in message
    },
  }
  assert !((dir / "bloated-mpeg2-loudnorm.mkv").is_file() ?? false)
}

test test_normalize_skips_existing_output { |ctx|
  let dir = test.temp_dir(ctx, name: "loudnorm-skip")?
  let src = dir / "tone-1khz.wav"
  src.write((p"fixtures/generated/tone-1khz.wav").read_bytes()?)?
  let dst = dir / "tone-1khz-loudnorm.wav"
  dst.write(bytes.from_text("keep me"))?
  match loudnorm.normalize(src) {
    Ok(code) => {
      assert code == 0
    },
    Err(_) => {
      assert false
    },
  }
  assert dst.read_text()? == "keep me"
}
