##! Native movies entry point. Routes the scan subcommand to the
##! XSH scan library; other subcommands still run under Python.

use helptexts
use scan

proc print_help(text: Str) {
  let _ = io.write_stdout(text)
}

proc fail_usage(message: Str) {
  eprint $helptexts.USAGE_SCAN
  eprint f"tool movies scan: error: {message}"
  exit 2
}

let argv = args
if argv.len() == 0 or argv[0] == "-h" or argv[0] == "--help" {
  print_help(helptexts.HELP_SCAN)
  exit 0
}
if argv[0] != "scan" {
  eprint $helptexts.USAGE_SCAN
  eprint f"tool movies: error: invalid choice: '{argv[0]}'"
  exit 2
}
var paths: List[Path] = []
var i = 1
while i < argv.len() {
  let token = argv[i]
  if token == "-h" or token == "--help" {
    print_help(helptexts.HELP_SCAN)
    exit 0
  } else if token.starts_with("-") and token != "-" {
    fail_usage(f"unrecognized arguments: {token}")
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
