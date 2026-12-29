use crop

proc repeated(rect: crop.CropRect, count: Int) -> List[crop.CropRect] {
  var out: List[crop.CropRect] = []
  var i = 0
  while i < count {
    out += [rect]
    i += 1
  }
  out
}

test test_parse_cropdetect_extracts_all_rectangles {
  let stderr = "[Parsed_cropdetect_0 @ 0x1] x1:40 x2:679 y1:60 y2:419 w:640 h:360 x:40 y:60 pts:0 t:0.0 crop=640:360:40:60\n[Parsed_cropdetect_0 @ 0x1] x1:40 x2:679 y1:60 y2:419 w:640 h:360 x:40 y:60 pts:1 t:0.1 crop=640:360:40:60\n"
  assert crop.parse_cropdetect(stderr) == [
    crop.CropRect(width: 640, height: 360, x: 40, y: 60),
    crop.CropRect(width: 640, height: 360, x: 40, y: 60),
  ]
  assert crop.ffmpeg_filter(crop.CropRect(width: 640, height: 360, x: 40, y: 60)) == "crop=640:360:40:60"
}

test test_parse_cropdetect_recorded_output {
  let recorded = (p"fixtures/cropdetect-bordered.txt").read_text()?
  let rects = crop.parse_cropdetect(recorded)
  assert rects.len() == 24
  for rect in rects {
    assert rect == crop.CropRect(width: 640, height: 360, x: 40, y: 60)
  }
}

test test_select_crop_accepts_strong_consensus {
  let crop_rect = crop.CropRect(width: 640, height: 360, x: 40, y: 60)
  let noise = crop.CropRect(width: 638, height: 358, x: 42, y: 60)
  assert crop.select_crop(repeated(crop_rect, 8) + [noise], 720, 480) == crop_rect
}

test test_select_crop_rejects_ambiguous_geometry {
  let crop_rect = crop.CropRect(width: 640, height: 360, x: 40, y: 60)
  let alternate = crop.CropRect(width: 720, height: 360, x: 0, y: 60)
  assert crop.select_crop(repeated(crop_rect, 6) + repeated(alternate, 3), 720, 480) == null
}

test test_select_crop_treats_full_frame_as_no_crop {
  let full = crop.CropRect(width: 720, height: 480, x: 0, y: 0)
  assert crop.select_crop(repeated(full, 9), 720, 480) == null
}

test test_select_crop_rejects_out_of_bounds_geometry {
  let invalid = crop.CropRect(width: 700, height: 470, x: 40, y: 20)
  assert crop.select_crop(repeated(invalid, 9), 720, 480) == null
}

test test_select_crop_vetoes_modal_crop_contradicted_by_full_frame {
  let crop_rect = crop.CropRect(width: 320, height: 120, x: 0, y: 30)
  let full = crop.CropRect(width: 320, height: 180, x: 0, y: 0)
  assert crop.select_crop(repeated(crop_rect, 30) + repeated(full, 6), 320, 180) == null
}

test test_select_crop_widens_modal_crop_to_cover_larger_observations {
  let crop_rect = crop.CropRect(width: 320, height: 120, x: 0, y: 30)
  let expanded = crop.CropRect(width: 320, height: 150, x: 0, y: 15)
  assert crop.select_crop(repeated(crop_rect, 30) + repeated(expanded, 6), 320, 180) == expanded
}

test test_select_crop_keeps_modal_crop_when_expansion_is_isolated {
  let crop_rect = crop.CropRect(width: 640, height: 360, x: 40, y: 60)
  let outlier = crop.CropRect(width: 640, height: 400, x: 40, y: 40)
  assert crop.select_crop(repeated(crop_rect, 18) + [outlier], 720, 480) == crop_rect
}

test test_detect_crop_finds_fixed_black_borders {
  let path = p"../../tests/movies/fixtures/generated/bordered-720x480.mp4"
  assert crop.detect_crop(path, 1.0, 720, 480, 3, 2) == crop.CropRect(width: 640, height: 360, x: 40, y: 60)
}

test test_detect_crop_full_frame_has_no_crop {
  let path = p"../../tests/movies/fixtures/generated/sdr-1280x720.mp4"
  assert crop.detect_crop(path, 1.0, 1280, 720, 2, 2) == null
}
