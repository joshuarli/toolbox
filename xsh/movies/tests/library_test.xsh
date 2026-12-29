use library

test test_format_size {
  assert library.format_size(0) == "0B"
  assert library.format_size(1024) == "1.0K"
  assert library.format_size(66759) == "65.19K"
  assert library.format_size(1048576) == "1.0M"
}

test test_escape_html {
  assert library.escape_html("<a href=\"x\">'&'</a>") == "&lt;a href=&quot;x&quot;&gt;&#x27;&amp;&#x27;&lt;/a&gt;"
  assert library.escape_html("plain.mkv") == "plain.mkv"
}

test test_movie_extension {
  assert library.movie_extension("Film.MKV")
  assert library.movie_extension("clip.mp4")
  assert !library.movie_extension("notes.txt")
  assert !library.movie_extension("noext")
}

test test_generate_html_matches_golden {
  let movie = library.MovieInfo(
    filename: "two-audio.mkv",
    size: 66759,
    size_pretty: "65.19K",
    duration: 2.023,
    duration_pretty: "00:00:02",
    bitrate: 264000,
    bitrate_pretty: "264 kb/s",
    video_codec: "h264",
    video_encoder: "Unknown",
    video_resolution: "160x90",
    audio_codec: "aac",
    audio_bitrate: "Unknown",
    poster: "",
    director: "Ada Example",
    year: "2001",
  )
  let golden = (p"fixtures/library-golden.html").read_text()?
  assert library.generate_html([movie]) == golden
}
