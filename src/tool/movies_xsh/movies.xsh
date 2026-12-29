##! Native movies entry point. Routes the scan and merge-srt
##! subcommands to the XSH libraries; other subcommands still run
##! under Python.

use helptexts
use merge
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
} else {
  eprint $helptexts.USAGE_SCAN
  eprint f"tool movies: error: invalid choice: '{argv[0]}'"
  exit 2
}
