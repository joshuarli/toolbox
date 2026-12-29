##! Native movies entry point. Routes the scan and merge-srt
##! subcommands to the XSH libraries; other subcommands still run
##! under Python.

use encode
use helptexts
use library
use loudnorm
use prepare
use verified
use merge
use mkv
use scan

proc print_help(text: Str) {
  let _ = io.write_stdout(text)
}

proc fail_usage(usage: Str, prog: Str, message: Str) {
  eprint $usage
  eprint f"{prog}: error: {message}"
  exit 2
}

let argv = args
if argv.len() == 0 or argv[0] == "-h" or argv[0] == "--help" {
  print_help(helptexts.HELP_SCAN)
  exit 0
}
if argv[0] == "scan" {
  var paths: List[Path] = []
  var i = 1
  var options_done = false
  while i < argv.len() {
    let token = argv[i]
    if !options_done and token == "--" {
      options_done = true
    } else if !options_done and (token == "-h" or token == "--help") {
      print_help(helptexts.HELP_SCAN)
      exit 0
    } else if !options_done and token.starts_with("-") and token != "-" {
      fail_usage(helptexts.USAGE_SCAN, "tool movies scan", f"unrecognized arguments: {token}")
    } else {
      paths += [Path(token)]
    }
    i += 1
  }
  if paths.is_empty() {
    paths = [p"."]
  }
  match scan.scan(paths) {
    Ok(_) => exit 0,
    Err(e) => {
      eprint f"tool movies scan: error: {e.message}"
      exit 1
    }
  }
} else if argv[0] == "merge-srt" {
  var directory: Str? = null
  var extras: List[Str] = []
  var i = 1
  var options_done = false
  while i < argv.len() {
    let token = argv[i]
    if !options_done and token == "--" {
      options_done = true
    } else if !options_done and (token == "-h" or token == "--help") {
      print_help(helptexts.HELP_MERGE_SRT)
      exit 0
    } else if !options_done and token.starts_with("-") and token != "-" {
      fail_usage(helptexts.USAGE_MERGE_SRT, "tool movies merge-srt", f"unrecognized arguments: {token}")
    } else if directory == null {
      directory = token
    } else {
      extras += [token]
    }
    i += 1
  }
  if directory == null {
    fail_usage(helptexts.USAGE_MERGE_SRT, "tool movies merge-srt", "the following arguments are required: directory")
  }
  if !extras.is_empty() {
    fail_usage(helptexts.USAGE_MERGE_SRT, "tool movies merge-srt", f"unrecognized arguments: {extras.join(separator: " ")}")
  }
  let dir_text = directory ?? ""
  match merge.merge_all(Path(dir_text)) {
    Ok(code) => exit code,
    Err(message) => {
      eprint $message
      exit 1
    }
  }
} else if argv[0] == "mkvtomp4" {
  var apply = false
  var dest: Str? = null
  var files: List[Str] = []
  var i = 1
  var options_done = false
  while i < argv.len() {
    let token = argv[i]
    if !options_done and token == "--" {
      options_done = true
    } else if !options_done and (token == "-h" or token == "--help") {
      print_help(helptexts.HELP_MKVTOMP4)
      exit 0
    } else if !options_done and token == "--apply" {
      apply = true
    } else if !options_done and token == "--dest" {
      if i + 1 >= argv.len() {
        fail_usage(helptexts.USAGE_MKVTOMP4, "tool movies mkvtomp4", "argument --dest: expected one argument")
      }
      dest = argv[i + 1]
      i += 1
    } else if !options_done and token.starts_with("--dest=") {
      dest = token[7..]
    } else if !options_done and token.starts_with("-") and token != "-" {
      fail_usage(helptexts.USAGE_MKVTOMP4, "tool movies mkvtomp4", f"unrecognized arguments: {token}")
    } else {
      files += [token]
    }
    i += 1
  }
  if files.is_empty() {
    fail_usage(helptexts.USAGE_MKVTOMP4, "tool movies mkvtomp4", "the following arguments are required: file")
  }
  for file in files {
    match mkv.remux(Path(file), apply, dest) {
      Ok(code) => {
        if code != 0 {
          exit code
        }
      }
      Err(message) => {
        eprint $message
        exit 1
      }
    }
  }
  exit 0
} else if argv[0] == "loudnorm" {
  var files: List[Str] = []
  var i = 1
  var options_done = false
  while i < argv.len() {
    let token = argv[i]
    if !options_done and token == "--" {
      options_done = true
    } else if !options_done and (token == "-h" or token == "--help") {
      print_help(helptexts.HELP_LOUDNORM)
      exit 0
    } else if !options_done and token.starts_with("-") and token != "-" {
      fail_usage(helptexts.USAGE_LOUDNORM, "tool movies loudnorm", f"unrecognized arguments: {token}")
    } else {
      files += [token]
    }
    i += 1
  }
  if files.is_empty() {
    fail_usage(helptexts.USAGE_LOUDNORM, "tool movies loudnorm", "the following arguments are required: file")
  }
  for file in files {
    match loudnorm.normalize(Path(file)) {
      Ok(_) => {}
      Err(message) => {
        eprint $message
        exit 1
      }
    }
  }
  exit 0
} else if argv[0] == "generate-library" {
  if argv.len() < 2 or argv[1] == "-h" or argv[1] == "--help" {
    print_help(helptexts.HELP_GENERATE_LIBRARY)
    exit 0
  }
  let sub = argv[1]
  if sub != "generate" and sub != "fetch" {
    eprint $helptexts.USAGE_GENERATE_LIBRARY
    eprint f"tool movies generate-library: error: invalid choice: '{sub}'"
    exit 2
  }
  var positional: Str? = null
  var extras: List[Str] = []
  var i = 2
  var options_done = false
  while i < argv.len() {
    let token = argv[i]
    if !options_done and token == "--" {
      options_done = true
    } else if !options_done and (token == "-h" or token == "--help") {
      if sub == "generate" {
        print_help(helptexts.HELP_GENERATE_LIBRARY_GENERATE)
      } else {
        print_help(helptexts.HELP_GENERATE_LIBRARY_FETCH)
      }
      exit 0
    } else if !options_done and token.starts_with("-") and token != "-" {
      if sub == "generate" {
        fail_usage(helptexts.USAGE_GENERATE_LIBRARY_GENERATE, "tool movies generate-library generate", f"unrecognized arguments: {token}")
      } else {
        fail_usage(helptexts.USAGE_GENERATE_LIBRARY_FETCH, "tool movies generate-library fetch", f"unrecognized arguments: {token}")
      }
    } else if positional == null {
      positional = token
    } else {
      extras += [token]
    }
    i += 1
  }
  if positional == null {
    if sub == "generate" {
      fail_usage(helptexts.USAGE_GENERATE_LIBRARY_GENERATE, "tool movies generate-library generate", "the following arguments are required: directory")
    } else {
      fail_usage(helptexts.USAGE_GENERATE_LIBRARY_FETCH, "tool movies generate-library fetch", "the following arguments are required: query")
    }
  }
  if !extras.is_empty() {
    if sub == "generate" {
      fail_usage(helptexts.USAGE_GENERATE_LIBRARY_GENERATE, "tool movies generate-library generate", f"unrecognized arguments: {extras.join(separator: " ")}")
    } else {
      fail_usage(helptexts.USAGE_GENERATE_LIBRARY_FETCH, "tool movies generate-library fetch", f"unrecognized arguments: {extras.join(separator: " ")}")
    }
  }
  let argument = positional ?? ""
  if sub == "generate" {
    match library.run_generate(Path(argument)) {
      Ok(_) => exit 0,
      Err(message) => {
        eprint $message
        exit 1
      }
    }
  } else {
    match library.run_fetch(argument) {
      Ok(_) => exit 0,
      Err(message) => {
        eprint $message
        exit 1
      }
    }
  }
} else if argv[0] == "prepare" {
  var paths: List[Path] = []
  var ffmpeg_only = false
  var extras: List[Str] = []
  var i = 1
  var options_done = false
  while i < argv.len() {
    let token = argv[i]
    if !options_done and token == "--" {
      options_done = true
    } else if !options_done and (token == "-h" or token == "--help") {
      print_help(helptexts.HELP_PREPARE)
      exit 0
    } else if !options_done and token == "--ffmpeg-only" {
      ffmpeg_only = true
    } else if !options_done and token.starts_with("-") and token != "-" {
      if token.starts_with("--ffmpeg-only=") {
        fail_usage(helptexts.USAGE_PREPARE, "tool movies prepare", f"argument --ffmpeg-only: ignored explicit argument '{token.split("=")[1]}'")
      } else {
        fail_usage(helptexts.USAGE_PREPARE, "tool movies prepare", f"unrecognized arguments: {token}")
      }
    } else {
      paths += [Path(token)]
    }
    i += 1
  }
  if paths.is_empty() {
    fail_usage(helptexts.USAGE_PREPARE, "tool movies prepare", "the following arguments are required: paths")
  }
  var swift_source = p"hardware_decode.swift"
  match process.script_path() {
    Ok(script) => {
      swift_source = script.parent / "hardware_decode.swift"
    }
    Err(_) => {}
  }
  match prepare.prepare_paths_cmd(paths, swift_source, ffmpeg_only) {
    Ok(code) => exit code,
    Err(message) => {
      eprint $message
      exit 1
    }
  }
} else if argv[0] == "optimize" or argv[0] == "convert" or argv[0] == "inspect" or argv[0] == "compare" {
  let sub = argv[0]
  var usage = helptexts.USAGE_OPTIMIZE
  var help_page = helptexts.HELP_OPTIMIZE
  if sub == "convert" {
    usage = helptexts.USAGE_CONVERT
    help_page = helptexts.HELP_CONVERT
  } else if sub == "inspect" {
    usage = helptexts.USAGE_INSPECT
    help_page = helptexts.HELP_INSPECT
  } else if sub == "compare" {
    usage = helptexts.USAGE_COMPARE
    help_page = helptexts.HELP_COMPARE
  }
  var paths: List[Path] = []
  var in_place = false
  var i = 1
  var options_done = false
  while i < argv.len() {
    let token = argv[i]
    if !options_done and token == "--" {
      options_done = true
    } else if !options_done and (token == "-h" or token == "--help") {
      print_help(help_page)
      exit 0
    } else if !options_done and token == "--in-place" and sub == "optimize" {
      in_place = true
    } else if !options_done and token.starts_with("-") and token != "-" {
      fail_usage(usage, f"tool movies {sub}", f"unrecognized arguments: {token}")
    } else {
      paths += [Path(token)]
    }
    i += 1
  }
  var required = "paths"
  if sub == "inspect" {
    required = "path"
  } else if sub == "compare" {
    required = "original candidate"
  }
  if paths.is_empty() {
    fail_usage(usage, f"tool movies {sub}", f"the following arguments are required: {required}")
  }
  var swift_source = p"hardware_decode.swift"
  match process.script_path() {
    Ok(script) => {
      swift_source = script.parent / "hardware_decode.swift"
    }
    Err(_) => {}
  }
  if sub == "inspect" {
    match verified.inspect_cmd("ffmpeg", paths[0], swift_source) {
      Ok(_) => exit 0,
      Err(message) => {
        eprint $message
        exit 1
      }
    }
  } else if sub == "compare" {
    if paths.len() < 2 {
      fail_usage(usage, "tool movies compare", "the following arguments are required: candidate")
    }
    if paths.len() > 2 {
      fail_usage(usage, "tool movies compare", f"unrecognized arguments: {paths[2].display()}")
    }
    match verified.compare_cmd("ffmpeg", paths[0], paths[1]) {
      Ok(_) => exit 0,
      Err(message) => {
        eprint $message
        exit 1
      }
    }
  } else {
    match verified.process_paths_cmd("ffmpeg", paths, swift_source, sub == "optimize", in_place) {
      Ok(code) => exit code,
      Err(message) => {
        eprint $message
        exit 1
      }
    }
  }
} else if argv[0] == "encode" {
  var preset = ""
  var paths: List[Path] = []
  var hdr_policy = "abort"
  var progress_mode = "auto"
  var assume_yes = false
  var no_crop = false
  var delete_source = false
  var in_place = false
  var tmp_dir: Path? = null
  var extras: List[Str] = []
  var i = 1
  var options_done = false
  while i < argv.len() {
    let token = argv[i]
    if !options_done and token == "--" {
      options_done = true
    } else if !options_done and (token == "-h" or token == "--help") {
      print_help(helptexts.HELP_ENCODE)
      exit 0
    } else if !options_done and token == "--no-crop" {
      no_crop = true
    } else if !options_done and (token == "-y" or token == "--yes") {
      assume_yes = true
    } else if !options_done and token == "--delete" {
      delete_source = true
    } else if !options_done and token == "--in-place" {
      in_place = true
    } else if !options_done and (token == "--hdr-policy" or token.starts_with("--hdr-policy=") or token == "--tmp-dir" or token.starts_with("--tmp-dir=") or token == "--progress" or token.starts_with("--progress=")) {
      var value = ""
      var inline = token.split("=")
      if inline.len() == 2 {
        value = inline[1]
      } else if i + 1 < argv.len() {
        i += 1
        value = argv[i]
      } else {
        fail_usage(helptexts.USAGE_ENCODE, "tool movies encode", f"argument {token}: expected one argument")
      }
      if token.starts_with("--hdr-policy") {
        if value == "abort" or value == "retag" or value == "tonemap" {
          hdr_policy = value
        } else {
          fail_usage(helptexts.USAGE_ENCODE, "tool movies encode", f"argument --hdr-policy: invalid choice: '{value}' (choose from abort, retag, tonemap)")
        }
      } else if token.starts_with("--tmp-dir") {
        tmp_dir = Path(value)
      } else if value == "auto" or value == "live" or value == "plain" {
        progress_mode = value
      } else {
        fail_usage(helptexts.USAGE_ENCODE, "tool movies encode", f"argument --progress: invalid choice: '{value}' (choose from auto, live, plain)")
      }
    } else if !options_done and token.starts_with("-") and token != "-" {
      fail_usage(helptexts.USAGE_ENCODE, "tool movies encode", f"unrecognized arguments: {token}")
    } else if preset == "" {
      preset = token
    } else {
      paths += [Path(token)]
    }
    i += 1
  }
  if preset == "" and paths.is_empty() {
    fail_usage(helptexts.USAGE_ENCODE, "tool movies encode", "the following arguments are required: preset, paths")
  }
  if preset == "" {
    fail_usage(helptexts.USAGE_ENCODE, "tool movies encode", "the following arguments are required: preset")
  }
  if !(preset in encode.PRESET_NAMES) {
    fail_usage(helptexts.USAGE_ENCODE, "tool movies encode", f"argument preset: invalid choice: '{preset}' (choose from {encode.PRESET_NAMES.join(separator: ", ")})")
  }
  if paths.is_empty() {
    fail_usage(helptexts.USAGE_ENCODE, "tool movies encode", "the following arguments are required: paths")
  }
  let args = encode.EncodeArgs(
    preset: preset,
    paths: paths,
    hdr_policy: hdr_policy,
    assume_yes: assume_yes,
    no_crop: no_crop,
    delete_source: delete_source,
    in_place: in_place,
    tmp_dir: tmp_dir,
    progress_mode: progress_mode,
  )
  match encode.run_from_args(args) {
    Ok(code) => exit code,
    Err(message) => {
      if message.starts_with("usage:") {
        fail_usage(helptexts.USAGE_ENCODE, "tool movies encode", message[6..])
      } else {
        eprint $message
        exit 1
      }
    }
  }
} else {
  eprint $helptexts.USAGE_SCAN
  eprint f"tool movies: error: invalid choice: '{argv[0]}'"
  exit 2
}
