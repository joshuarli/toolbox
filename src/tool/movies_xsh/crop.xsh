##! Black-border crop detection: cropdetect output parsing, consensus
##! selection over sampled frames, and the ffmpeg sampling driver.

const CROP_SAMPLES: Int = 12
const CROP_FRAMES_PER_SAMPLE: Int = 3
const CROP_CONSENSUS: Float = 0.75
const CROP_MIN_OBSERVATIONS: Int = 6
const CROP_FILTER: Str = "cropdetect=limit=24:round=2:reset=1:skip=0"

## A detected crop rectangle.
export type CropRect = {width: Int, height: Int, x: Int, y: Int}

## The ffmpeg crop filter for a rectangle.
export pure ffmpeg_filter(rect: CropRect) -> Str {
  f"crop={rect.width}:{rect.height}:{rect.x}:{rect.y}"
}

pure digit_at(text: Str, i: Int) -> Bool {
  if i >= text.byte_len() {
    false
  } else {
    let ch = text[i..i + 1]
    ch >= "0" and ch <= "9"
  }
}

pure read_int(text: Str, start: Int) -> List[Int] {
  var value = 0
  var i = start
  while digit_at(text, i) {
    value = value * 10 + (text[i..i + 1].parse_int() ?? 0)
    i += 1
  }
  [value, i]
}

pure read_rect(text: Str, start: Int) -> CropRect? {
  let first = read_int(text, start)
  if first[1] >= text.byte_len() or text[first[1]..first[1] + 1] != ":" {
    return null
  }
  let second = read_int(text, first[1] + 1)
  if second[1] >= text.byte_len() or text[second[1]..second[1] + 1] != ":" {
    return null
  }
  let third = read_int(text, second[1] + 1)
  if third[1] >= text.byte_len() or text[third[1]..third[1] + 1] != ":" {
    return null
  }
  let fourth = read_int(text, third[1] + 1)
  CropRect(width: first[0], height: second[0], x: third[0], y: fourth[0])
}

## Extracts every crop rectangle from cropdetect output.
export pure parse_cropdetect(stderr: Str) -> List[CropRect] {
  var out: List[CropRect] = []
  var i = 0
  while i + 5 <= stderr.byte_len() {
    if stderr[i..i + 5] == "crop=" {
      let rect = read_rect(stderr, i + 5)
      if rect != null {
        out += [rect]
      }
      i += 5
    } else {
      i += 1
    }
  }
  out
}

pure valid_crop(rect: CropRect, source_width: Int, source_height: Int) -> Bool {
  rect.width > 0 and rect.height > 0 and rect.x >= 0 and rect.y >= 0 and rect.x + rect.width <= source_width and rect.y + rect.height <= source_height
}

pure rect_contains(outer: CropRect, inner: CropRect) -> Bool {
  inner.x >= outer.x and inner.y >= outer.y and inner.x + inner.width <= outer.x + outer.width and inner.y + inner.height <= outer.y + outer.height
}

pure union_rect(rects: List[CropRect]) -> CropRect {
  var x0 = rects[0].x
  var y0 = rects[0].y
  var x1 = rects[0].x + rects[0].width
  var y1 = rects[0].y + rects[0].height
  for rect in rects {
    if rect.x < x0 {
      x0 = rect.x
    }
    if rect.y < y0 {
      y0 = rect.y
    }
    if rect.x + rect.width > x1 {
      x1 = rect.x + rect.width
    }
    if rect.y + rect.height > y1 {
      y1 = rect.y + rect.height
    }
  }
  CropRect(width: x1 - x0, height: y1 - y0, x: x0, y: y0)
}

pure count_rect(rects: List[CropRect], needle: CropRect) -> Int {
  var total = 0
  for rect in rects {
    if rect == needle {
      total += 1
    }
  }
  total
}

## Selects the consensus crop over candidates, widening to cover larger
## observations when more than one contradicts the modal rectangle.
export pure select_crop(candidates: List[CropRect], source_width: Int, source_height: Int) -> CropRect? {
  var valid: List[CropRect] = []
  for rect in candidates {
    if valid_crop(rect, source_width, source_height) {
      valid += [rect]
    }
  }
  if valid.len() < CROP_MIN_OBSERVATIONS {
    return null
  }
  var winner = valid[0]
  var votes = 0
  for rect in valid {
    let count = count_rect(valid, rect)
    if count > votes {
      votes = count
      winner = rect
    }
  }
  if votes.float() / valid.len().float() < CROP_CONSENSUS {
    return null
  }
  let full = CropRect(width: source_width, height: source_height, x: 0, y: 0)
  if winner == full {
    return null
  }
  var exceeding: List[CropRect] = []
  for rect in valid {
    if !rect_contains(winner, rect) {
      exceeding += [rect]
    }
  }
  if exceeding.len() >= 2 {
    let union = union_rect([winner] + exceeding)
    if union == full {
      return null
    }
    return union
  }
  winner
}

pure sample_times(duration: Float, samples: Int) -> List[Float] {
  var out: List[Float] = []
  if duration <= 0.0 or samples <= 0 {
    return out
  }
  var n = 1
  while n <= samples {
    out += [duration * n.float() / (samples + 1).float()]
    n += 1
  }
  out
}

## Detects a fixed crop by sampling frames across the file.
export proc detect_crop(path: Path, duration: Float, source_width: Int, source_height: Int, samples: Int, frames_per_sample: Int) -> CropRect? {
  if source_width <= 0 or source_height <= 0 or frames_per_sample <= 0 {
    return null
  }
  var candidates: List[CropRect] = []
  for timestamp in sample_times(duration, samples) {
    var argv = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "info", "-ss", timestamp.format(precision: 6), "-i", path.display(), "-map", "0:v:0", "-an", "-sn", "-dn", "-frames:v", f"{frames_per_sample}", "-vf", CROP_FILTER, "-f", "null", "-"]
    let limit = time.seconds(20)
    match try run.capture --text --timeout=limit @argv {
      Ok(captured) => {
        if (captured.status.exit_code() ?? 1) == 0 {
          candidates += parse_cropdetect(captured.stderr)
        }
      }
      Err(_) => {}
    }
  }
  select_crop(candidates, source_width, source_height)
}
