##! tool launcher dispatcher. The shell bootstrap (packaging/scripts/tool)
##! acquires the pinned XSH runtime and execs this script; all dispatch,
##! frozen-help, and routing logic lives here. TOOL_XSH is exported by the
##! bootstrap and names the runtime used to run the disk/movies entries.

const TOP_USAGE = "usage: tool [-h] {disk,movies} ..."
const MOVIES_USAGE = "usage: tool movies [-h]\n                   {prepare,optimize,convert,inspect,compare,encode,generate-library} ..."
const GENLIB_USAGE = "usage: tool movies generate-library [-h] {generate,fetch} ..."

proc fail2(message: Str) {
  eprint f"ERROR: {message}"
  exit 2
}

proc usage_error(prog: Str, usage: Str, message: Str) {
  eprint $usage
  eprint f"{prog}: error: {message}"
  exit 2
}

proc package_dir() -> Path? {
  match process.script_path() {
    Ok(script) => script.parent.parent,
    Err(_) => null,
  }
}

proc resolve_disk_entry() -> Path {
  let override = env.get("TOOL_DISK_ENTRY") ?? ""
  if override != "" {
    return Path(override)
  }
  match package_dir() {
    null => {
      let _ = fail2("could not locate the entry point at disk_xsh/disk.xsh")
      p""
    },
    value => (value ?? p"") / "disk_xsh" / "disk.xsh",
  }
}

proc resolve_movies_entry() -> Path {
  let override = env.get("TOOL_MOVIES_ENTRY") ?? ""
  if override != "" {
    return Path(override)
  }
  match package_dir() {
    null => {
      let _ = fail2("could not locate the entry point at movies_xsh/movies.xsh")
      p""
    },
    value => (value ?? p"") / "movies_xsh" / "movies.xsh",
  }
}

proc frozen_text(help_file: Path, name: Str) -> Str? {
  match help_file.read_text() {
    Err(_) => null,
    Ok(text) => {
      let prefix = f"export const {name}: Str = "
      for line in text.split("\n") {
        if line.starts_with(prefix) {
          let literal = line[prefix.byte_len()..]
          match json.decode(literal) {
            Ok(value) => {
              match value.require(Str) {
                Ok(decoded) => return decoded,
                Err(_) => return null,
              }
            }
            Err(_) => return null,
          }
        }
      }
      null
    }
  }
}

proc print_frozen(help_file: Path, name: Str) -> Bool {
  match frozen_text(help_file, name) {
    null => false,
    value => {
      let _ = io.write_stdout(value ?? "")
      true
    }
  }
}

proc run_entry(entry: Path, rest: List[Str]) {
  if !(entry.is_file() ?? false) {
    fail2(f"could not locate the entry point at {entry.display()}")
  }
  let runtime = env.get("TOOL_XSH") ?? ""
  if runtime == "" {
    fail2("XSH runtime is not available (TOOL_XSH unset)")
  }
  var full: List[Str] = [runtime, entry.display(), "--"]
  full += rest
  let status = run.status @full
  match status.shell_code() {
    Ok(code) => exit code,
    Err(_) => exit 1,
  }
}

proc try_frozen_disk(entry: Path, rest: List[Str]) -> Bool {
  let help_file = entry.parent / "helptexts.xsh"
  if !(help_file.is_file() ?? false) {
    return false
  }
  if rest.len() == 1 {
    if rest[0] == "--help-top" {
      return print_frozen(help_file, "HELP_TOP")
    }
    if rest[0] == "-h" or rest[0] == "--help" {
      return print_frozen(help_file, "HELP_DISK")
    }
  }
  if rest.len() == 2 and (rest[1] == "-h" or rest[1] == "--help") {
    let upper = rest[0].upper()
    if upper == "INFO" or upper == "SCAN" or upper == "BENCH" or upper == "QUALIFY" or upper == "SHRED" {
      return print_frozen(help_file, f"HELP_{upper}")
    }
  }
  false
}

proc try_frozen_movies(entry: Path, rest: List[Str]) -> Bool {
  let help_file = entry.parent / "helptexts.xsh"
  if !(help_file.is_file() ?? false) {
    return false
  }
  if rest.len() == 2 and (rest[1] == "-h" or rest[1] == "--help") {
    var const_name = ""
    if rest[0] == "scan" {
      const_name = "HELP_SCAN"
    } else if rest[0] == "merge-srt" {
      const_name = "HELP_MERGE_SRT"
    } else if rest[0] == "mkvtomp4" {
      const_name = "HELP_MKVTOMP4"
    } else if rest[0] == "loudnorm" {
      const_name = "HELP_LOUDNORM"
    } else if rest[0] == "prepare" {
      const_name = "HELP_PREPARE"
    } else if rest[0] == "optimize" {
      const_name = "HELP_OPTIMIZE"
    } else if rest[0] == "convert" {
      const_name = "HELP_CONVERT"
    } else if rest[0] == "inspect" {
      const_name = "HELP_INSPECT"
    } else if rest[0] == "compare" {
      const_name = "HELP_COMPARE"
    } else if rest[0] == "encode" {
      const_name = "HELP_ENCODE"
    }
    if const_name != "" {
      return print_frozen(help_file, const_name)
    }
  }
  if rest.len() == 3 and rest[0] == "generate-library" and (rest[2] == "-h" or rest[2] == "--help") {
    if rest[1] == "generate" {
      return print_frozen(help_file, "HELP_GENERATE_LIBRARY_GENERATE")
    }
    if rest[1] == "fetch" {
      return print_frozen(help_file, "HELP_GENERATE_LIBRARY_FETCH")
    }
  }
  false
}

proc print_top_help() {
  let entry = resolve_disk_entry()
  let help_file = entry.parent / "helptexts.xsh"
  if print_frozen(help_file, "HELP_TOP") {
    exit 0
  }
  fail2(f"could not locate the entry point at {entry.display()}")
}

let argv = args
if argv.is_empty() or (argv.len() == 1 and (argv[0] == "-h" or argv[0] == "--help")) {
  print_top_help()
}
if argv[0] == "-h" or argv[0] == "--help" {
  print_top_help()
}
if argv[0] == "disk" {
  let entry = resolve_disk_entry()
  var rest: List[Str] = []
  var i = 1
  while i < argv.len() {
    rest += [argv[i]]
    i += 1
  }
  if try_frozen_disk(entry, rest) {
    exit 0
  }
  run_entry(entry, rest)
} else if argv[0] == "movies" {
  if argv.len() < 2 {
    usage_error("tool movies", MOVIES_USAGE, "the following arguments are required: movies_cmd")
  }
  if argv[1] == "-h" or argv[1] == "--help" {
    let entry = resolve_movies_entry()
    let help_file = entry.parent / "helptexts.xsh"
    if print_frozen(help_file, "HELP_MOVIES") {
      exit 0
    }
    fail2(f"could not locate the entry point at {entry.display()}")
  }
  let native = ["scan", "merge-srt", "mkvtomp4", "loudnorm", "prepare", "optimize", "convert", "inspect", "compare", "encode"]
  if argv[1] in native {
    let entry = resolve_movies_entry()
    var rest: List[Str] = []
    var i = 1
    while i < argv.len() {
      rest += [argv[i]]
      i += 1
    }
    if try_frozen_movies(entry, rest) {
      exit 0
    }
    run_entry(entry, rest)
  } else if argv[1] == "generate-library" {
    if argv.len() < 3 {
      usage_error("tool movies generate-library", GENLIB_USAGE, "the following arguments are required: library_cmd")
    }
    if argv[2] == "generate" or argv[2] == "fetch" {
      let entry = resolve_movies_entry()
      var rest: List[Str] = []
      var i = 1
      while i < argv.len() {
        rest += [argv[i]]
        i += 1
      }
      if try_frozen_movies(entry, rest) {
        exit 0
      }
      run_entry(entry, rest)
    } else if argv[2] == "-h" or argv[2] == "--help" {
      let entry = resolve_movies_entry()
      let help_file = entry.parent / "helptexts.xsh"
      if print_frozen(help_file, "HELP_GENERATE_LIBRARY") {
        exit 0
      }
      fail2(f"could not locate the entry point at {entry.display()}")
    } else if argv[2].starts_with("-") {
      usage_error("tool movies generate-library", GENLIB_USAGE, f"unrecognized arguments: {argv[2]}")
    } else {
      usage_error("tool movies generate-library", GENLIB_USAGE, f"argument library_cmd: invalid choice: '{argv[2]}' (choose from 'generate', 'fetch')")
    }
  } else if argv[1].starts_with("-") {
    usage_error("tool movies", MOVIES_USAGE, f"unrecognized arguments: {argv[1]}")
  } else {
    usage_error("tool movies", MOVIES_USAGE, f"argument movies_cmd: invalid choice: '{argv[1]}' (choose from 'prepare', 'optimize', 'convert', 'inspect', 'compare', 'encode', 'generate-library')")
  }
} else if argv[0].starts_with("-") {
  usage_error("tool", TOP_USAGE, f"unrecognized arguments: {argv[0]}")
} else {
  usage_error("tool", TOP_USAGE, f"argument command: invalid choice: '{argv[0]}' (choose from 'disk', 'movies')")
}
