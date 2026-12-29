##! Static movie-library page generation and TMDB metadata fetch
##! with on-disk poster/metadata caching.

use library_text
use probe

const TMDB_KEY_HINT: Str = "set TMDB_API_KEY or store it with `vault set TMDB_API_KEY`"

## Whether a filename has a movie extension.
export pure movie_extension(name: Str) -> Bool {
  let lower = name.lower()
  var suffix = ""
  var i = lower.byte_len() - 1
  while i >= 0 {
    if lower[i..i + 1] == "." {
      suffix = lower[i..]
      break
    }
    i -= 1
  }
  match suffix {
    ".mkv" => true,
    ".mp4" => true,
    ".mov" => true,
    ".avi" => true,
    ".wmv" => true,
    ".flv" => true,
    ".webm" => true,
    ".m4v" => true,
    else => false,
  }
}

proc expand_home(path: Path) -> Path {
  let text = path.display()
  let home = env.get("HOME") ?? ""
  if text == "~" {
    Path(home)
  } else if text.starts_with("~/") {
    Path(home) / text[2..]
  } else {
    path
  }
}

## Resolves the movie data directory (MOVIES_DATA_DIR or XDG default).
export proc data_dir() -> Path {
  var base = Path(env.get("HOME") ?? "") / ".local" / "share"
  let xdg = env.get("XDG_DATA_HOME") ?? ""
  if xdg != "" {
    base = Path(xdg)
  }
  let override = env.get("MOVIES_DATA_DIR") ?? ""
  if override != "" {
    expand_home(Path(override))
  } else {
    expand_home(base / "tool" / "movies")
  }
}

proc poster_dir() -> Path {
  data_dir() / "movie-library-data"
}

## A movie's cached or fetched metadata.
export type MovieMeta = {director: Str, year: Str, poster: Str, title: Str}

proc ensure_tmdb_key() -> Str? {
  let existing = env.get("TMDB_API_KEY") ?? ""
  if existing != "" {
    return existing
  }
  let which_argv = ["which", "vault"]
  var vault_path = ""
  match try run.capture --text @which_argv {
    Ok(captured) => {
      if (captured.status.exit_code() ?? 1) == 0 {
        vault_path = captured.stdout.trim()
      }
    }
    Err(_) => {}
  }
  if vault_path == "" {
    return null
  }
  let argv = ["vault", "get", "TMDB_API_KEY"]
  var key = ""
  match try run.capture --text --timeout=time.seconds(120) @argv {
    Ok(captured) => {
      if (captured.status.exit_code() ?? 1) == 0 {
        key = captured.stdout.trim()
      }
    }
    Err(_) => {}
  }
  if key == "" {
    null
  } else {
    key
  }
}

pure as_map(value: Any) -> Map[Str, Any] {
  value.require(Map[Str, Any]) ?? {}
}

pure map_str(map: Map[Str, Any], key: Str) -> Str {
  probe.to_str(map.get(key) ?? null)
}

pure stem_without_ext(name: Str) -> Str {
  var dot = -1
  var i = 0
  while i < name.byte_len() {
    if name[i..i + 1] == "." {
      dot = i
    }
    i += 1
  }
  if dot <= 0 {
    name
  } else {
    name[..dot]
  }
}

pure percent_encode(text: Str) -> Str {
  let raw = bytes.from_text(text)
  var out = ""
  for byte in raw {
    let ch = (bytes.from_ints([byte])?).utf8() ?? ""
    let safe = (ch >= "A" and ch <= "Z") or (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") or ch == "-" or ch == "_" or ch == "." or ch == "~" or ch == "/"
    if safe {
      out += ch
    } else {
      let hex = "0123456789ABCDEF"
      out += f"%{hex[byte / 16..byte / 16 + 1]}{hex[byte % 16..byte % 16 + 1]}"
    }
  }
  out
}

proc fetch_text(url: Str) -> Result[Str, Str] {
  match net.request(request: {method: "GET", url: url, timeout: time.seconds(30)}) {
    Ok(resp) => {
      if resp.status < 200 or resp.status > 299 {
        Err(f"HTTP {resp.status}")
      } else {
        Ok(resp.body.decode_lossy())
      }
    }
    Err(e) => Err(e.message),
  }
}

proc fetch_meta(query: Str) -> Result[MovieMeta?, Str] {
  let clean_name = stem_without_ext(query)
  let digest = hash.md5(bytes.from_text(clean_name)).hex()
  let dir = poster_dir()
  if !(dir.is_dir() ?? false) {
    match dir.mkdir(parents: true) {
      Ok(_) => print f"Using movie data directory: {dir.display()}",
      Err(_) => {}
    }
  }
  let meta_path = dir / f"{digest}.json"
  let poster_path = dir / f"{digest}.jpg"
  if meta_path.is_file() ?? false {
    match meta_path.read_text() {
      Ok(text) => {
        match json.decode(text) {
          Ok(raw) => {
            let map = as_map(raw)
            return Ok(MovieMeta(director: map_str(map, "director"), year: map_str(map, "year"), poster: map_str(map, "poster"), title: map_str(map, "title")))
          }
          Err(_) => {}
        }
      }
      Err(_) => {}
    }
  }
  let key = match ensure_tmdb_key() {
    null => {
      return Err(f"error: no TMDb API key; {TMDB_KEY_HINT}")
    },
    value => value ?? "",
  }
  let search_url = f"https://api.themoviedb.org/3/search/movie?api_key={key}&query={percent_encode(clean_name)}"
  let search_text = match fetch_text(search_url) {
    Ok(value) => value,
    Err(e) => {
      print f"Error fetching metadata for {clean_name}: {e}"
      return Ok(null)
    }
  }
  let search_doc = match json.decode(search_text) {
    Ok(raw) => as_map(raw),
    Err(e) => {
      print f"Error fetching metadata for {clean_name}: {e.message}"
      return Ok(null)
    }
  }
  let results = match search_doc.get("results") {
    value => as_map_list(value),
  }
  if results.is_empty() {
    print f"No results found for: {clean_name}"
    return Ok(null)
  }
  let movie_id = probe.to_int(results[0].get("id") ?? null)
  let detail_url = f"https://api.themoviedb.org/3/movie/{movie_id}?api_key={key}&append_to_response=credits"
  let detail_text = match fetch_text(detail_url) {
    Ok(value) => value,
    Err(e) => {
      print f"Error fetching metadata for {clean_name}: {e}"
      return Ok(null)
    }
  }
  let full = match json.decode(detail_text) {
    Ok(raw) => as_map(raw),
    Err(e) => {
      print f"Error fetching metadata for {clean_name}: {e.message}"
      return Ok(null)
    }
  }
  var director = "Unknown"
  let credits = as_map(full.get("credits") ?? null)
  for person in as_map_list(credits.get("crew") ?? null) {
    if map_str(person, "job") == "Director" {
      let pname = map_str(person, "name")
      if pname != "" {
        director = pname
      }
      break
    }
  }
  let release_date = map_str(full, "release_date")
  var year = "Unknown"
  if release_date != "" {
    year = release_date.split("-")[0]
    if year == "" {
      year = "Unknown"
    }
  }
  let poster_rel = map_str(full, "poster_path")
  if poster_rel != "" {
    let img_url = f"https://image.tmdb.org/t/p/w200{poster_rel}"
    match net.download(request: {method: "GET", url: img_url, timeout: time.seconds(30), path: poster_path}) {
      Ok(_) => {}
      Err(e) => {
        print f"Error fetching metadata for {clean_name}: {e.message}"
        return Ok(null)
      }
    }
  }
  var poster = ""
  if poster_path.is_file() ?? false {
    poster = poster_path.display()
  }
  let title_value = map_str(full, "title")
  var meta_title = clean_name
  if title_value != "" {
    meta_title = title_value
  }
  let meta = MovieMeta(director: director, year: year, poster: poster, title: meta_title)
  var poster_value: Any = null
  if poster != "" {
    poster_value = poster
  }
  let cache: Map[Str, Any] = {director: meta.director, year: meta.year, poster: poster_value, title: meta.title}
  match json.encode(cache) {
    Ok(text) => {
      let _ = meta_path.write_atomic(text)
    }
    Err(_) => {}
  }
  Ok(meta)
}

pure as_map_list(value: Any) -> List[Map[Str, Any]] {
  match value {
    items => {
      var out: List[Map[Str, Any]] = []
      let raw_list = items.require(List[Any]) ?? []
      for item in raw_list {
        out += [as_map(item)]
      }
      out
    }
  }
}

pure trim_fixed(text: Str) -> Str {
  var out = text
  if "." in out {
    while out.ends_with("0") and out.byte_len() > 1 {
      out = out[..out.byte_len() - 1]
    }
    if out.ends_with(".") {
      out += "0"
    }
  }
  out
}

## Formats a byte count the way the Python generator did.
export pure format_size(size_bytes: Int) -> Str {
  if size_bytes == 0 {
    return "0B"
  }
  let units = ["B", "K", "M", "G", "T", "P"]
  var i = 0
  var divisor = 1.0
  while i < 5 and size_bytes.float() / divisor >= 1024.0 {
    divisor *= 1024.0
    i += 1
  }
  f"{trim_fixed((size_bytes.float() / divisor).format(precision: 2))}{units[i]}"
}

pure pad2(n: Int) -> Str {
  if n < 10 {
    f"0{n}"
  } else {
    f"{n}"
  }
}

pure duration_pretty(seconds: Float) -> Str {
  let total = probe.trunc_float(seconds)
  let hours = total / 3600
  let minutes = (total % 3600) / 60
  let secs = total % 60
  f"{pad2(hours)}:{pad2(minutes)}:{pad2(secs)}"
}

pure float_display(value: Float) -> Str {
  trim_fixed(value.format(precision: 6))
}

## Escapes text for HTML the way Python html.escape does.
export pure escape_html(text: Str) -> Str {
  var out = text.replace(with: "&amp;", "&")
  out = out.replace(with: "&lt;", "<")
  out = out.replace(with: "&gt;", ">")
  out = out.replace(with: "&quot;", "\"")
  out = out.replace(with: "&#x27;", "'")
  out
}

## One movie row's display data.
export type MovieInfo = {
  filename: Str,
  size: Int,
  size_pretty: Str,
  duration: Float,
  duration_pretty: Str,
  bitrate: Int,
  bitrate_pretty: Str,
  video_codec: Str,
  video_encoder: Str,
  video_resolution: Str,
  audio_codec: Str,
  audio_bitrate: Str,
  poster: Str,
  director: Str,
  year: Str,
}

## Outcome of probing one file: a movie, a soft error, or a fatal error.
export type InfoOutcome = {movie: MovieInfo?, error: Str, fatal: Bool}

proc get_movie_info(filepath: Path) -> InfoOutcome {
  var ffprobe_found = false
  let which_argv = ["which", "ffprobe"]
  match try run.capture --text @which_argv {
    Ok(captured) => {
      ffprobe_found = (captured.status.exit_code() ?? 1) == 0
    }
    Err(_) => {}
  }
  if !ffprobe_found {
    return InfoOutcome(movie: null, error: "ffprobe not found", fatal: false)
  }
  let doc_result = probe.ffprobe_document(filepath)
  let info = match doc_result {
    Ok(value) => probe.info_from_json(value),
    Err(_) => {
      return InfoOutcome(movie: null, error: "Failed to parse ffprobe output", fatal: false)
    }
  }
  let size_result = fs.stat(filepath)
  let raw_size = match size_result {
    Ok(st) => st.size,
    Err(e) => {
      return InfoOutcome(movie: null, error: e.message, fatal: false)
    },
  }
  let filename = filepath.name
  let meta_result = fetch_meta(filename)
  let empty_meta = MovieMeta(director: "", year: "", poster: "", title: "")
  let meta = match meta_result {
    Ok(found) => {
      match found {
        null => empty_meta,
        value => value ?? empty_meta,
      }
    }
    Err(message) => {
      return InfoOutcome(movie: null, error: message, fatal: true)
    },
  }
  var duration = 0.0
  var duration_text = "Unknown"
  let duration_value = info.format.duration
  if duration_value != 0.0 {
    duration = duration_value
    duration_text = duration_pretty(duration_value)
  }
  var bitrate = 0
  var bitrate_text = "Unknown"
  if info.format.bit_rate != 0 {
    bitrate = info.format.bit_rate
    bitrate_text = f"{bitrate / 1000} kb/s"
  }
  var video_codec = "Unknown"
  var video_encoder = "Unknown"
  var video_resolution = "Unknown"
  var audio_codec = "Unknown"
  var audio_bitrate = "Unknown"
  for stream_value in info.streams {
    if stream_value.codec_type == "video" and video_codec == "Unknown" {
      if stream_value.codec_name != "" {
        video_codec = stream_value.codec_name
      }
      video_encoder = map_str(stream_value.tags, "encoder")
      if video_encoder == "" {
        video_encoder = "Unknown"
      }
      if stream_value.width != 0 and stream_value.height != 0 {
        video_resolution = f"{stream_value.width}x{stream_value.height}"
      }
    } else if stream_value.codec_type == "audio" and audio_codec == "Unknown" {
      audio_codec = stream_value.codec_name
      if audio_codec == "" {
        audio_codec = map_str(stream_value.tags, "codec")
        if audio_codec == "" {
          audio_codec = "Unknown"
        }
      }
      if stream_value.bit_rate != 0 {
        audio_bitrate = f"{stream_value.bit_rate / 1000} kb/s"
      }
    }
  }
  var director = meta.director
  if director == "" {
    director = "Unknown"
  }
  var year = meta.year
  if year == "" {
    year = "Unknown"
  }
  InfoOutcome(movie: MovieInfo(
    filename: filename,
    size: raw_size,
    size_pretty: format_size(raw_size),
    duration: duration,
    duration_pretty: duration_text,
    bitrate: bitrate,
    bitrate_pretty: bitrate_text,
    video_codec: video_codec,
    video_encoder: video_encoder,
    video_resolution: video_resolution,
    audio_codec: audio_codec,
    audio_bitrate: audio_bitrate,
    poster: meta.poster,
    director: director,
    year: year,
  ), error: "", fatal: false)
}

pure render_row(movie: MovieInfo) -> Str {
  var video_info = movie.video_codec
  if movie.video_encoder != "Unknown" {
    video_info = f"{movie.video_codec} ({movie.video_encoder})"
  }
  var poster_html = "<div class=\"poster\" style=\"display:flex;align-items:center;justify-content:center;font-size:10px;color:#aaa;text-align:center\">N/A</div>"
  if movie.poster != "" {
    poster_html = f"<img src=\"{movie.poster}\" class=\"poster\">"
  }
  let video_details = f"""
            <span class="badge res" onclick="addFilter(5, this.innerText)">{movie.video_resolution}</span>
            <span class="badge codec" onclick="addFilter(5, this.innerText)">{video_info}</span>
            <span class="badge" onclick="addFilter(5, this.innerText)">{movie.bitrate_pretty}</span>
""" + "        "
  var audio_text = f"{movie.audio_codec} "
  if movie.audio_bitrate != "Unknown" {
    audio_text += f"({movie.audio_bitrate})"
  }
  f"""
                <tr>
                    <td>{poster_html}</td>
                    <td style="font-weight: 500;">{escape_html(movie.filename)}</td>
                    <td>{movie.year}</td>
                    <td><span class="badge" onclick="addFilter(3, this.innerText)">{movie.director}</span></td>
                    <td data-sort="{movie.size}">{movie.size_pretty}</td>
                    <td data-sort="{movie.bitrate}">{video_details}</td>
                    <td><span class="badge codec" onclick="addFilter(6, this.innerText)">{audio_text}</span></td>
                    <td data-sort="{float_display(movie.duration)}" class="duration">{movie.duration_pretty}</td>
                </tr>
""" + "        "
}

## Renders the full library page for the given movies.
export pure generate_html(movies: List[MovieInfo]) -> Str {
  var rows = ""
  for movie in movies {
    rows += render_row(movie)
  }
  library_text.HTML_HEAD_A + library_text.CSS_TEXT + library_text.HTML_HEAD_B + rows + library_text.HTML_TAIL
}

type DirEntry = {name: Str, kind: Str, path: Path}

proc list_entries(directory: Path) -> Result[List[DirEntry], Error] {
  var out: List[DirEntry] = []
  for entry in fs.children(directory)? {
    out += [DirEntry(name: entry.name, kind: entry.kind, path: entry.path)]
  }
  Ok(out)
}

## Generates library.html in the current directory for one directory.
export proc run_generate(directory: Path) -> Result[Int, Str] {
  var files: List[Path] = []
  match list_entries(directory) {
    Err(e) => {
      return Err(e.message)
    },
    Ok(entries) => {
      for entry in entries {
        if entry.kind == "file" and movie_extension(entry.name) {
          files += [directory / entry.name]
        }
      }
    }
  }
  if files.is_empty() {
    print f"No movie files found in {directory.display()}"
    return Ok(0)
  }
  print f"Found {files.len()} movie files. Processing..."
  var movies: List[MovieInfo] = []
  for file in files {
    let _ = io.write_stdout(f"Processing {file.display()}...\r")
    let outcome = get_movie_info(file)
    if outcome.fatal {
      return Err(outcome.error)
    }
    match outcome.movie {
      null => print f"\nError processing {file.display()}: {outcome.error}",
      value => {
        movies += [value ?? MovieInfo(filename: "", size: 0, size_pretty: "", duration: 0.0, duration_pretty: "", bitrate: 0, bitrate_pretty: "", video_codec: "", video_encoder: "", video_resolution: "", audio_codec: "", audio_bitrate: "", poster: "", director: "", year: "")]
      }
    }
  }
  print "\nGenerating library.html..."
  let page = p"library.html"
  match page.write_atomic(generate_html(movies)) {
    Ok(_) => {}
    Err(e) => {
      return Err(e.message)
    },
  }
  print "Done! Open library.html to see your library."
  Ok(0)
}

## Fetches and prints metadata for one query.
export proc run_fetch(query: Str) -> Result[Int, Str] {
  print f"Fetching metadata for: {query}..."
  match fetch_meta(query) {
    Err(message) => Err(message),
    Ok(found) => {
      match found {
        null => {
          print "Failed to fetch metadata."
          Ok(0)
        }
        value => {
          let meta = value ?? MovieMeta(director: "", year: "", poster: "", title: "")
          var title = meta.title
          if title == "" {
            title = query
          }
          print f"Successfully fetched metadata for: {title}"
          var director_text = "None"
          if meta.director != "" {
            director_text = meta.director
          }
          print f"Director: {director_text}"
          var year_text = "None"
          if meta.year != "" {
            year_text = meta.year
          }
          print f"Year: {year_text}"
          var poster_text = "None"
          if meta.poster != "" {
            poster_text = meta.poster
          }
          print f"Poster cached at: {poster_text}"
          Ok(0)
        }
      }
    }
  }
}
