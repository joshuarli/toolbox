##! tool disk entry point: scan, bench, qualify and shred run as an
##! unprivileged parent that revalidates and spawns a sudo/re-exec XSH
##! worker for raw or destructive work, passing attachment identity
##! and geometry. Fixture mode serves differential tests only.

use backend
use diskio
use helptexts
use integrity
use model
use report
use safety
use shred
use workloads

proc fail_with(message: Str) {
  eprint f"ERROR: {message}"
  exit 2
}

proc fail_usage(usage: Str, prog: Str, message: Str) {
  eprint $usage
  eprint f"{prog}: error: {message}"
  exit 2
}

proc fail_top_unknowns(unknowns: List[Str]) {
  eprint ${helptexts.USAGE_TOP}
  eprint f"tool: error: unrecognized arguments: {unknowns.join(separator: " ")}"
  exit 2
}

proc print_help(text: Str) {
  let _ = io.write_stdout(text)
}

proc platform_kind() -> Platform {
  var kind = Linux
  match system.uname() {
    Ok(u) => {
      if u.sysname == "Darwin" {
        let version = (run.text sw_vers -productVersion) ?? ""
        let trimmed = version.trim()
        if trimmed == "" {
          fail_with("could not determine macOS version; tool requires macOS 26+")
        }
        let major_text = trimmed.split(".")[0]
        match major_text.parse_int() {
          Ok(major) => {
            if major < 26 {
              fail_with(f"tool requires macOS 26+; found macOS {trimmed}")
            }
          }
          Err(_) => {
            fail_with(f"could not parse macOS version '{trimmed}'; tool requires macOS 26+")
          }
        }
        kind = Macos
      } else if u.sysname == "Linux" {
        kind = Linux
      } else {
        fail_with(f"tool disk requires macOS 26+ or Linux; found {u.sysname}")
      }
    }
    Err(_) => {
      fail_with("unsupported platform")
    }
  }
  kind
}

pure help_for(command: DiskCommand) -> Str {
  match command {
    Info => helptexts.HELP_INFO,
    Scan => helptexts.HELP_SCAN,
    Bench => helptexts.HELP_BENCH,
    Qualify => helptexts.HELP_QUALIFY,
    Shred => helptexts.HELP_SHRED,
    else => helptexts.HELP_DISK,
  }
}

pure usage_for(command: DiskCommand) -> Str {
  match command {
    Info => helptexts.USAGE_INFO,
    Scan => helptexts.USAGE_SCAN,
    Bench => helptexts.USAGE_BENCH,
    Qualify => helptexts.USAGE_QUALIFY,
    Shred => helptexts.USAGE_SHRED,
    else => helptexts.USAGE_DISK,
  }
}

## One accepted long flag: its canonical spelling and value arity.
export type FlagSpec = {long: Str, takes_value: Bool}

## Disk subcommands as a closed set.
export enum DiskCommand: Str {
  List = "list",
  Info = "info",
  Scan = "scan",
  Bench = "bench",
  Qualify = "qualify",
  Shred = "shred",
}

## Host platforms as a closed set; modules take the wire spelling.
export enum Platform: Str { Macos = "macos", Linux = "linux" }

pure command_wire(command: DiskCommand) -> Str {
  match command {
    List => "list",
    Info => "info",
    Scan => "scan",
    Bench => "bench",
    Qualify => "qualify",
    Shred => "shred",
  }
}

pure platform_wire(platform: Platform) -> Str {
  match platform {
    Macos => "macos",
    Linux => "linux",
  }
}

## Fully parsed disk command line.
export type Parsed = {
  command: DiskCommand,
  disks: List[Str],
  seconds: Int,
  report_path: Path?,
  unmount: Bool,
  verify_only: Bool,
  sampled: Bool,
  mode: shred.ShredMode,
  multi_pass: Bool,
  crypto_erase: Bool,
}

pure resolve_flag(name: Str, specs: List[FlagSpec]) -> Str? {
  var prefixed: List[Str] = []
  for spec in specs {
    if spec.long == name {
      return spec.long
    }
    if name != "" and spec.long.starts_with(name) {
      prefixed += [spec.long]
    }
  }
  if prefixed.len() == 1 {
    prefixed[0]
  } else {
    null
  }
}

pure spec_takes_value(long: Str, specs: List[FlagSpec]) -> Bool {
  for spec in specs {
    if spec.long == long {
      return spec.takes_value
    }
  }
  false
}

proc parse_args(command: DiskCommand, tokens: List[Str]) -> Parsed {
  var specs: List[FlagSpec] = []
  if command == Scan {
    specs = [FlagSpec(long: "unmount", takes_value: false), FlagSpec(long: "report", takes_value: true)]
  } else if command == Bench {
    specs = [
      FlagSpec(long: "seconds", takes_value: true),
      FlagSpec(long: "unmount", takes_value: false),
      FlagSpec(long: "report", takes_value: true),
    ]
  } else if command == Qualify {
    specs = [
      FlagSpec(long: "seconds", takes_value: true),
      FlagSpec(long: "report", takes_value: true),
      FlagSpec(long: "verify-only", takes_value: false),
      FlagSpec(long: "sampled", takes_value: false),
    ]
  } else if command == Shred {
    specs = [
      FlagSpec(long: "naive", takes_value: false),
      FlagSpec(long: "ata", takes_value: false),
      FlagSpec(long: "overwrite", takes_value: false),
      FlagSpec(long: "multi-pass", takes_value: false),
      FlagSpec(long: "crypto-erase", takes_value: false),
      FlagSpec(long: "recover", takes_value: false),
    ]
  }
  let usage = usage_for(command)
  let prog = f"tool disk {command_wire(command)}"
  var disks: List[Str] = []
  var seconds = 30
  var report_path: Path? = null
  var unmount = false
  var verify_only = false
  var sampled = false
  var mode: shred.ShredMode = shred.Naive
  var seen_mode: Str? = null
  var multi_pass = false
  var crypto_erase = false
  var unknowns: List[Str] = []
  var positional_only = false
  var i = 0
  while i < tokens.len() {
    let token = tokens[i]
    if positional_only {
      disks += [token]
      i += 1
      continue
    }
    if token == "--" {
      positional_only = true
      i += 1
      continue
    }
    if token == "-h" or token == "--help" {
      print_help(help_for(command))
      exit 0
    }
    if token.starts_with("--") {
      let parts = token.split("=")
      let name = parts[0][2..]
      var inline: Str? = null
      if parts.len() > 1 {
        inline = parts[1..].join(separator: "=")
      }
      let resolved = resolve_flag(name, specs)
      if name == "help" {
        print_help(help_for(command))
        exit 0
      }
      if resolved == null {
        unknowns += [f"--{name}"]
        i += 1
        continue
      }
      let long = resolved
      let takes = spec_takes_value(long, specs)
      var value: Str? = inline
      if takes {
        if value == null {
          if i + 1 >= tokens.len() {
            fail_usage(usage, prog, f"argument --{long}: expected one argument")
          }
          value = tokens[i + 1]
          i += 1
        }
      } else if inline != null {
        fail_usage(usage, prog, f"argument --{long}: ignored explicit argument '{inline}'")
      }
      if long == "seconds" {
        let raw = value ?? ""
        match raw.parse_int() {
          Ok(n) => {
            seconds = n
          }
          Err(_) => {
            fail_usage(usage, prog, f"argument --seconds: invalid int value: '{raw}'")
          }
        }
      } else if long == "report" {
        report_path = fp"{value ?? ""}"
      } else if long == "unmount" {
        unmount = true
      } else if long == "verify-only" {
        verify_only = true
      } else if long == "sampled" {
        sampled = true
      } else if command == Shred {
        if seen_mode != null and seen_mode != long {
          fail_usage(usage, prog, f"argument --{long}: not allowed with argument --{seen_mode}")
        }
        seen_mode = long
        if long == "ata" {
          mode = shred.Erase
        } else if long == "overwrite" {
          mode = shred.Overwrite
        } else if long == "recover" {
          mode = shred.Recover
        } else if long == "multi-pass" {
          multi_pass = true
        } else if long == "crypto-erase" {
          crypto_erase = true
        } else {
          mode = shred.Naive
        }
      }
      i += 1
      continue
    }
    if token.starts_with("-") and token != "-" {
      unknowns += [token]
      i += 1
      continue
    }
    disks += [token]
    i += 1
  }
  if !unknowns.is_empty() {
    fail_top_unknowns(unknowns)
  }
  Parsed(
    command: command,
    disks: disks,
    seconds: seconds,
    report_path: report_path,
    unmount: unmount,
    verify_only: verify_only,
    sampled: sampled,
    mode: mode,
    multi_pass: multi_pass,
    crypto_erase: crypto_erase,
  )
}

pure is_decimal(text: Str) -> Bool {
  if text == "" {
    return false
  }
  var i = 0
  while i < text.byte_len() {
    let b = text.byte_at(i) ?? 0
    if b < 48 or b > 57 {
      return false
    }
    i += 1
  }
  true
}

proc read_confirmation(prompt: Str) -> Str {
  let _ = io.write_stdout(prompt)
  io.stdin_line() ?? ""
}

proc prompt_disk(kind: Str, level: Str) -> Result[model.DiskInfo, Error] {
  let physical = backend.physical_disks(kind)?
  let root = backend.root_backing_disks(kind)?
  var eligible: List[model.DiskInfo] = []
  for identifier in physical {
    match backend.disk_info(kind, identifier) {
      Ok(info) => {
        let refusal = if level == "erasable" {
          model.validate_erasable(info, physical, root)
        } else {
          model.validate_readable(info, physical)
        }
        if refusal == null {
          eligible += [info]
        }
      }
      Err(e) => {
        eprint f"Skipping {identifier}: {e.message}"
      }
    }
  }
  if eligible.is_empty() {
    return Err(safety.SafetyError.Refused("no suitable disks found; connect one and try again"))
  }
  print "Available disks:"
  for position in range(eligible.len()) {
    let formatted = model.format_disk(eligible[position])?
    print f"  {position + 1}) {formatted}"
  }
  let last = eligible.len()
  var attempts = 0
  while attempts < 100 {
    let response = read_confirmation(f"Select a disk [1-{last}] (or q to quit): ")
    let text = response.trim().lower()
    if text == "q" or text == "quit" or text == "exit" {
      return Err(safety.SafetyError.Refused("cancelled by user"))
    }
    if is_decimal(text) {
      let n = text.parse_int() ?? 0
      if n >= 1 and n <= last {
        return Ok(eligible[n - 1])
      }
    }
    print f"Enter a number 1-{last} or q to quit."
    attempts += 1
  }
  Err(safety.SafetyError.Refused("no disk selected"))
}

proc select_targets(kind: Str, disks: List[Str], level: Str) -> List[safety.Target] {
  var identifiers: List[Str] = []
  if disks.is_empty() {
    if !unix.isatty(0) {
      fail_with("no disk specified and stdin is not interactive; pass a disk identifier explicitly")
    }
    match prompt_disk(kind, level) {
      Ok(info) => {
        identifiers += [info.identifier]
      }
      Err(e) => {
        fail_with(e.message)
      }
    }
  } else {
    var seen: List[Str] = []
    for disk in disks {
      match model.normalize_disk(disk) {
        Err(e) => {
          fail_with(e.message)
        }
        Ok(identifier) => {
          if identifier in seen {
            fail_with(f"duplicate disk: {identifier}")
          }
          seen += [identifier]
          identifiers += [identifier]
        }
      }
    }
  }
  var targets: List[safety.Target] = []
  for identifier in identifiers {
    var attachment = 0
    match backend.attachment_id(kind, identifier) {
      Ok(a) => {
        attachment = a
      }
      Err(e) => {
        fail_with(e.message)
      }
    }
    match backend.disk_info(kind, identifier) {
      Ok(info) => {
        var refusal: Str? = null
        if level == "erasable" {
          match backend.root_backing_disks(kind) {
            Ok(root) => {
              match backend.physical_disks(kind) {
                Ok(physical) => {
                  refusal = model.validate_erasable(info, physical, root)
                }
                Err(e) => {
                  fail_with(e.message)
                }
              }
            }
            Err(e) => {
              fail_with(e.message)
            }
          }
        } else {
          match backend.physical_disks(kind) {
            Ok(physical) => {
              refusal = model.validate_readable(info, physical)
            }
            Err(e) => {
              fail_with(e.message)
            }
          }
        }
        if refusal != null {
          fail_with(refusal)
        }
        targets += [safety.Target(info: info, attachment_id: attachment)]
      }
      Err(e) => {
        fail_with(e.message)
      }
    }
  }
  targets
}

proc require_confirmation(expected: Str) {
  let prompt = f"Type exactly '{expected}' to continue: "
  let response = read_confirmation(prompt)
  if response != expected {
    fail_with("confirmation did not match")
  }
}

proc make_partial_dir() -> Result[Path, Error] {
  let tmp = env.get("TMPDIR") ?? "/tmp"
  let pid = process.current_pid()?
  let dir = fp"{tmp}/tool-disk-{pid}"
  dir.mkdir(parents: true)?
  Ok(dir)
}

proc cleanup_partial_dir(dir: Path?) {
  if dir != null {
    let checked = dir
    let _ = run.status rm -rf $checked.display()
  }
}

proc spawn_worker(kind: Str, mode: Str, target: safety.Target, extras: List[Str]) -> Result[Int, Error] {
  let prefix = backend.privilege_prefix(kind)?
  let exe = applet.current_exe()?
  let script = process.script_path()?
  var argv: List[Str] = prefix + [
    exe.display(),
    script.display(),
    "--",
    "--run-worker",
    kind,
    mode,
    target.info.identifier,
    f"{target.attachment_id}",
    f"{target.info.total_size}",
    f"{target.info.block_size}",
    target.info.raw_node,
  ]
  argv += extras
  let status = run.status @argv
  status.exit_code()
}

proc start_keep_awake(kind: Str) -> Int {
  if kind == "macos" {
    let spawned = spawn run caffeinate -im ?
    match spawned {
      Ok(child) => child.pid,
      Err(_) => 0,
    }
  } else {
    let spawned = spawn run sleep infinity ?
    match spawned {
      Ok(child) => child.pid,
      Err(_) => 0,
    }
  }
}

proc stop_keep_awake(pid: Int) {
  if pid > 0 {
    let _ = process.kill(signal: "TERM", pid: pid)
  }
}

const MIB: Int = 1048576

pure full_extents(info: model.DiskInfo) -> List[workloads.NamedExtent] {
  let aligned = info.total_size - info.total_size % MIB
  var out: List[workloads.NamedExtent] = []
  if aligned > 0 {
    out += [workloads.NamedExtent(suffix: "", extent: workloads.Extent(offset: 0, size: aligned, block_size: MIB))]
  }
  if aligned != info.total_size {
    out += [workloads.NamedExtent(suffix: "-tail", extent: workloads.Extent(offset: aligned, size: info.total_size - aligned, block_size: info.block_size))]
  }
  out
}

pure sampled_extents(info: model.DiskInfo) -> List[workloads.NamedExtent] {
  if info.total_size <= 512 * MIB {
    return full_extents(info)
  }
  let regions = 20
  var budget = info.total_size / 50
  let cap = 8 * 1024 * MIB
  if budget > cap {
    budget = cap
  }
  var region_size = budget / regions
  region_size -= region_size % MIB
  if region_size <= 0 {
    return full_extents(info)
  }
  let stride = info.total_size / regions
  var out: List[workloads.NamedExtent] = []
  for index in range(regions) {
    var start = index * stride
    if index == regions - 1 {
      start = info.total_size - region_size
    }
    start -= start % MIB
    if start + region_size > info.total_size {
      continue
    }
    out += [workloads.NamedExtent(suffix: f"-sample{index + 1}", extent: workloads.Extent(offset: start, size: region_size, block_size: MIB))]
  }
  if out.is_empty() {
    return full_extents(info)
  }
  out
}

proc print_info_lines(info: model.DiskInfo) {
  match model.info_lines(info) {
    Ok(lines) => {
      for line in lines {
        print $line
      }
    }
    Err(e) => {
      fail_with(e.message)
    }
  }
}

pure reinsert_instructions(kind: Str, info: model.DiskInfo) -> List[Str] {
  if kind == "macos" {
    [
      f"diskutil eject {info.device_node}",
      "physically remove and reinsert the disk; find its new diskN; then:",
      f"  tool disk qualify --verify-only {info.identifier}",
    ]
  } else {
    [
      "physically remove and reinsert the disk; find its new identifier (tool disk); then:",
      f"  tool disk qualify --verify-only {info.identifier}",
    ]
  }
}

pure mode_wire(mode: shred.ShredMode) -> Str {
  match mode {
    shred.Naive => "naive",
    shred.Probe => "probe",
    shred.Erase => "erase",
    shred.Overwrite => "overwrite",
    shred.Recover => "recover",
  }
}

proc release_marker(marker: Path?) {
  if marker != null {
    let checked = marker
    match backend.automount_inhibit_release(checked) {
      Ok(_) => {}
      Err(_) => {}
    }
  }
}

proc inhibit_marker(kind: Str, target: safety.Target) -> Path? {
  var marker: Path? = null
  if kind == "linux" {
    match backend.automount_inhibit(kind, target.info.identifier, target.attachment_id) {
      Ok(found) => {
        marker = found
      }
      Err(e) => {
        fail_with(e.message)
      }
    }
  }
  marker
}

proc partial_for(dir: Path?, identifier: Str) -> Str {
  if dir == null {
    "none"
  } else {
    let checked = dir
    f"{checked.display()}/{identifier}.json"
  }
}

proc run_list(kind: Str) {
  var physical: List[Str] = []
  match backend.physical_disks(kind) {
    Ok(p) => {
      physical = p
    }
    Err(e) => {
      fail_with(e.message)
    }
  }
  var root: List[Str] = []
  match backend.root_backing_disks(kind) {
    Ok(r) => {
      root = r
    }
    Err(e) => {
      fail_with(e.message)
    }
  }
  for identifier in physical {
    match backend.disk_info(kind, identifier) {
      Ok(info) => {
        match model.format_disk(info) {
          Ok(line) => {
            print $line
          }
          Err(e) => {
            fail_with(e.message)
          }
        }
        let q = model.qualify_line(info, physical, root)
        print f"  qualify: {q}"
      }
      Err(e) => {
        eprint f"Skipping {identifier}: {e.message}"
      }
    }
  }
  exit 0
}

proc run_info(kind: Str, parsed: Parsed) {
  let targets = select_targets(kind, parsed.disks, "readable")
  let physical = backend.physical_disks(kind) ?? []
  let root = backend.root_backing_disks(kind) ?? []
  for target in targets {
    print_info_lines(target.info)
    let q = model.qualify_line(target.info, physical, root)
    print f"qualify:    {q}"
    print ""
  }
  exit 0
}

proc run_read_only(kind: Str, parsed: Parsed) {
  if parsed.command == Bench and parsed.seconds <= 0 {
    fail_with("--seconds must be > 0")
  }
  match backend.validate_privileges(kind) {
    Ok(_) => {}
    Err(e) => {
      fail_with(e.message)
    }
  }
  match report.check_report_path(parsed.report_path) {
    Ok(_) => {}
    Err(e) => {
      fail_with(e.message)
    }
  }
  let targets = select_targets(kind, parsed.disks, "readable")
  var workdir: Path? = null
  if parsed.report_path != null {
    match make_partial_dir() {
      Ok(dir) => {
        workdir = dir
      }
      Err(e) => {
        fail_with(e.message)
      }
    }
  }
  defer {
    cleanup_partial_dir(workdir)
  }
  var partials: List[Path] = []
  var any_failed = false
  for target in targets {
    print_info_lines(target.info)
    if parsed.unmount {
      print ""
      print "READ ONLY: nothing is written. The disk is unmounted first and left unmounted."
    } else {
      print ""
      print "READ ONLY: nothing is written, and mounted volumes stay mounted."
    }
    var marker: Path? = null
    if parsed.unmount {
      marker = inhibit_marker(kind, target)
      match backend.unmount_disk(kind, target.info.device_node) {
        Ok(_) => {}
        Err(e) => {
          release_marker(marker)
          fail_with(e.message)
        }
      }
    }
    defer {
      release_marker(marker)
    }
    let partial = partial_for(workdir, target.info.identifier)
    let extras = [if parsed.unmount { "1" } else { "0" }, partial, f"{parsed.seconds}"]
    var code = 0
    match spawn_worker(kind, command_wire(parsed.command), target, extras) {
      Ok(c) => {
        code = c
      }
      Err(e) => {
        release_marker(marker)
        cleanup_partial_dir(workdir)
        fail_with(e.message)
      }
    }
    release_marker(marker)
    if code == 130 {
      cleanup_partial_dir(workdir)
      exit 130
    }
    if code == 2 {
      cleanup_partial_dir(workdir)
      exit 2
    }
    if code != 0 {
      any_failed = true
    }
    if workdir != null {
      partials += [fp"{partial}"]
    }
  }
  if parsed.report_path != null {
    let report_path = parsed.report_path
    match report.write_final_report(report_path, command_wire(parsed.command), kind, partials) {
      Ok(_) => {}
      Err(e) => {
        cleanup_partial_dir(workdir)
        fail_with(e.message)
      }
    }
  }
  cleanup_partial_dir(workdir)
  if any_failed {
    exit 1
  }
  exit 0
}

proc run_qualify(kind: Str, parsed: Parsed) {
  if parsed.seconds <= 0 {
    fail_with("--seconds must be > 0")
  }
  match backend.validate_privileges(kind) {
    Ok(_) => {}
    Err(e) => {
      fail_with(e.message)
    }
  }
  match report.check_report_path(parsed.report_path) {
    Ok(_) => {}
    Err(e) => {
      fail_with(e.message)
    }
  }
  let targets = select_targets(kind, parsed.disks, "erasable")
  var workdir: Path? = null
  if parsed.report_path != null {
    match make_partial_dir() {
      Ok(dir) => {
        workdir = dir
      }
      Err(e) => {
        fail_with(e.message)
      }
    }
  }
  defer {
    cleanup_partial_dir(workdir)
  }
  var partials: List[Path] = []
  var any_failed = false
  for target in targets {
    let info = target.info
    print_info_lines(info)
    if parsed.verify_only {
      print ""
      print "VERIFY ONLY: the disk will be read and checked against data from a previous qualification."
    } else if parsed.sampled {
      print ""
      print "WARNING: THIS WILL OVERWRITE THE SAMPLED REGIONS OF THE DEVICE."
    } else {
      print ""
      print "WARNING: THIS WILL DESTROY ALL DATA ON THE DEVICE."
    }
    if parsed.sampled {
      let regions = sampled_extents(info)
      var covered = 0
      for region in regions {
        covered += region.extent.size
      }
      let pct = (covered.float() / info.total_size.float() * 100.0).format(precision: 1)
      print f"SAMPLED: the integrity pass covers {pct}% of capacity in {regions.len()} regions; this is not a full erase or full verification."
    }
    let verb = if parsed.verify_only { "VERIFY" } else { "ERASE" }
    require_confirmation(f"{verb} {info.identifier}")
    match shred.revalidate_target(kind, target, "erasable") {
      Ok(_) => {}
      Err(e) => {
        fail_with(e.message)
      }
    }
    let marker = inhibit_marker(kind, target)
    defer {
      release_marker(marker)
    }
    match backend.unmount_disk(kind, target.info.device_node) {
      Ok(_) => {}
      Err(e) => {
        release_marker(marker)
        fail_with(e.message)
      }
    }
    match shred.revalidate_target(kind, target, "unmounted") {
      Ok(_) => {}
      Err(e) => {
        release_marker(marker)
        fail_with(e.message)
      }
    }
    match backend.is_raw_device(kind, info.raw_node) {
      Ok(found) => {
        if !found {
          release_marker(marker)
          fail_with(f"raw device is unavailable: {info.raw_node}")
        }
      }
      Err(e) => {
        release_marker(marker)
        fail_with(e.message)
      }
    }
    let partial = partial_for(workdir, info.identifier)
    let verify01 = if parsed.verify_only { "1" } else { "0" }
    let sampled01 = if parsed.sampled { "1" } else { "0" }
    let extras = [f"{parsed.seconds}", verify01, sampled01, "0", partial]
    var code = 0
    match spawn_worker(kind, "qualify", target, extras) {
      Ok(c) => {
        code = c
      }
      Err(e) => {
        release_marker(marker)
        cleanup_partial_dir(workdir)
        fail_with(e.message)
      }
    }
    release_marker(marker)
    if code == 130 {
      cleanup_partial_dir(workdir)
      exit 130
    }
    if code == 2 {
      cleanup_partial_dir(workdir)
      exit 2
    }
    if code != 0 {
      print "Do not trust this disk."
      any_failed = true
    }
    print "Performance is not graded. The disk is left unmounted."
    if code == 0 and !parsed.verify_only {
      print ""
      print "To check that the data survives a power cycle:"
      for line in reinsert_instructions(kind, info) {
        var shown = line
        if parsed.sampled and "--verify-only" in line {
          shown = line.replace("--verify-only", with: "--verify-only --sampled")
        }
        print f"  {shown}"
      }
    }
    if workdir != null {
      partials += [fp"{partial}"]
    }
  }
  if parsed.report_path != null {
    let report_path = parsed.report_path
    let command_text = if parsed.verify_only {
      if parsed.sampled { "qualify --verify-only --sampled" } else { "qualify --verify-only" }
    } else if parsed.sampled {
      "qualify --sampled"
    } else {
      "qualify"
    }
    match report.write_final_report(report_path, command_text, kind, partials) {
      Ok(_) => {}
      Err(e) => {
        cleanup_partial_dir(workdir)
        fail_with(e.message)
      }
    }
  }
  cleanup_partial_dir(workdir)
  if any_failed {
    exit 1
  }
  exit 0
}

proc run_shred(kind: Str, parsed: Parsed) {
  if parsed.multi_pass {
    fail_with("multi-pass shredding is not implemented; no disk was changed")
  }
  if parsed.crypto_erase {
    fail_with("cryptographic erase is not implemented; no disk was changed")
  }
  let targets = select_targets(kind, parsed.disks, "erasable")
  var failed = false
  for target in targets {
    let info = target.info
    print_info_lines(info)
    var mode = parsed.mode
    if mode == shred.Recover {
      print ""
      print "Recovery clears toolbox's temporary ATA password. It does not confirm an interrupted erase completed."
      require_confirmation(f"RECOVER ATA {info.identifier}")
    } else if mode == shred.Overwrite {
      print ""
      print "SHRED: one host zero-overwrite pass, then a complete read-back verification. This can take hours on a large disk and cannot clear hidden or remapped sectors."
      require_confirmation(f"SHRED {info.identifier}")
    } else if mode == shred.Erase {
      if kind != "linux" {
        print "No erase command was issued. Use --overwrite only if the slower host write is acceptable."
        failed = true
        continue
      }
      var probe_code = 0
      match spawn_worker(kind, "probe", target, []) {
        Ok(c) => {
          probe_code = c
        }
        Err(e) => {
          fail_with(e.message)
        }
      }
      if probe_code != 0 {
        print "No erase command was issued. Use --overwrite only if the slower host write is acceptable."
        failed = true
        continue
      }
      print ""
      print "SHRED: run the drive's ATA Enhanced Security Erase. The device controls the erase; an interrupted run may leave its temporary ATA password active."
      require_confirmation(f"SHRED {info.identifier}")
    } else {
      print ""
      print "NAIVE SHRED destroys partition maps and overwrites disk and partition edges plus scattered regions with random bytes. Data remains recoverable. Use --overwrite for a full verified zero pass or --ata for firmware erase."
      require_confirmation(f"SHRED {info.identifier}")
    }
    match shred.revalidate_target(kind, target, "erasable") {
      Ok(_) => {}
      Err(e) => {
        fail_with(e.message)
      }
    }
    let marker = inhibit_marker(kind, target)
    defer {
      release_marker(marker)
    }
    match backend.unmount_disk(kind, target.info.device_node) {
      Ok(_) => {}
      Err(e) => {
        release_marker(marker)
        fail_with(e.message)
      }
    }
    match shred.revalidate_target(kind, target, "unmounted") {
      Ok(_) => {}
      Err(e) => {
        release_marker(marker)
        fail_with(e.message)
      }
    }
    match backend.is_raw_device(kind, info.raw_node) {
      Ok(found) => {
        if !found {
          release_marker(marker)
          fail_with(f"raw device is unavailable: {info.raw_node}")
        }
      }
      Err(e) => {
        release_marker(marker)
        fail_with(e.message)
      }
    }
    var code = 0
    match spawn_worker(kind, mode_wire(mode), target, []) {
      Ok(c) => {
        code = c
      }
      Err(e) => {
        release_marker(marker)
        fail_with(e.message)
      }
    }
    release_marker(marker)
    if code != 0 {
      eprint f"{info.identifier} remains unmounted (exit status {code})."
      failed = true
    } else {
      print "The disk is left unmounted."
    }
  }
  if failed {
    exit 1
  }
  exit 0
}

proc worker_fail(message: Str) {
  eprint f"ERROR: {message}"
  exit 2
}

proc print_banner(title: Str) {
  print ""
  print ${report.banner(title)}
  print ""
}

proc finish_suite(info: model.DiskInfo, records: List[report.TestRecord]) -> Bool {
  print ""
  print ${report.banner(f"SUMMARY {info.identifier}")}
  print ""
  var passed = true
  for record in records {
    print ${report.format_result(record)}
    if record.failure != null {
      passed = false
    }
  }
  var status = "PASS"
  if !passed {
    status = "FAIL"
  }
  print ""
  print f"OVERALL ({info.identifier}): {status}"
  passed
}

proc write_partial_or_fail(path_text: Str, info: model.DiskInfo, records: List[report.TestRecord]) {
  if path_text == "none" {
    return
  }
  match report.write_partial(fp"{path_text}", info, records) {
    Ok(_) => {}
    Err(e) => {
      worker_fail(e.message)
    }
  }
}

proc worker_revalidate(kind: Str, target: safety.Target, level: Str) {
  match shred.revalidate_target(kind, target, level) {
    Ok(_) => {}
    Err(e) => {
      worker_fail(e.message)
    }
  }
}

proc zero_stats() -> workloads.IoStats {
  workloads.IoStats(bytes: 0, bytes_per_second: 0, iops: 0.0, latency_p50_ns: null, latency_p99_ns: null, latency_p999_ns: null)
}

proc run_bench_workloads(kind: Str, target: safety.Target, h: diskio.DiskHandle, suite: List[workloads.Workload], level: Str, keep_going: Bool, records: List[report.TestRecord]) -> List[report.TestRecord] {
  var out = records
  var stopped = false
  for workload in suite {
    if stopped {
      break
    }
    worker_revalidate(kind, target, level)
    print_banner(workload.name)
    match workloads.execute(h, workload, target.info.total_size) {
      Ok(result) => {
        let record = report.TestRecord(
          name: result.name,
          elapsed_seconds: result.elapsed_ns.float() / 1000000000.0,
          failure: result.failure,
          note: null,
          report: report.ReportData(errors: result.errors, read: result.read, write: result.write),
        )
        print ${report.format_result(record)}
        out += [record]
        if record.failure != null and !keep_going {
          print f"\nStopping after {workload.name} failed; no further workload will start."
          stopped = true
        }
      }
      Err(e) => {
        let record = report.TestRecord(
          name: workload.name,
          elapsed_seconds: 0.0,
          failure: e.message,
          note: null,
          report: report.ReportData(errors: 1, read: zero_stats(), write: zero_stats()),
        )
        print ${report.format_result(record)}
        out += [record]
        if !keep_going {
          print f"\nStopping after {workload.name} failed; no further workload will start."
          stopped = true
        }
      }
    }
  }
  out
}

proc run_integrity_extents(kind: Str, target: safety.Target, h: diskio.DiskHandle, raw: Path, extents: List[workloads.NamedExtent], nonce: Bytes, verify_only: Bool, kind_name: Str, records: List[report.TestRecord]) -> List[report.TestRecord] {
  var out = records
  var stopped = false
  for named in extents {
    if stopped {
      break
    }
    worker_revalidate(kind, target, "unmounted")
    let name = integrity.integrity_name(kind_name, named.suffix)
    print_banner(name)
    match integrity.run_suite(h, raw, kind_name, [named], nonce, verify_only, target.info.block_size) {
      Ok(suite) => {
        var record = report.TestRecord(
          name: name,
          elapsed_seconds: 0.0,
          failure: "integrity suite produced no extent",
          note: null,
          report: null,
        )
        if !suite.extents.is_empty() {
          let extent_res = suite.extents[0]
          var failure = extent_res.failure
          if failure == null {
            var covered = extent_res.read_bytes
            if !verify_only and extent_res.write_bytes < covered {
              covered = extent_res.write_bytes
            }
            if covered != named.extent.size {
              failure = f"covered {covered} of {named.extent.size} bytes"
            }
          }
          record = report.TestRecord(
            name: extent_res.name,
            elapsed_seconds: extent_res.elapsed_ns.float() / 1000000000.0,
            failure: failure,
            note: null,
            report: report.ReportData(
              errors: extent_res.io_errors + extent_res.mismatches,
              read: workloads.summarize(extent_res.read_bytes, extent_res.blocks, extent_res.elapsed_ns, []),
              write: workloads.summarize(if verify_only { 0 } else { extent_res.write_bytes }, if verify_only { 0 } else { extent_res.blocks }, extent_res.elapsed_ns, []),
            ),
          )
        }
        print ${report.format_result(record)}
        out += [record]
        if record.failure != null and !verify_only {
          print f"\nStopping after {name} failed; no further workload will start."
          stopped = true
        }
      }
      Err(e) => {
        worker_fail(e.message)
      }
    }
  }
  out
}

proc worker_shred_notes(result: shred.ShredResult) {
  for note in result.notes {
    if note.starts_with("ERROR:") {
      eprint $note
    } else {
      print $note
    }
  }
}

proc worker_main(rest: List[Str]) {
  if rest.len() < 7 {
    worker_fail("internal disk worker requires arguments")
  }
  let kind = rest[0]
  let mode = rest[1]
  let identifier = rest[2]
  let expected_attachment = rest[3].parse_int() ?? -1
  let expected_total = rest[4].parse_int() ?? -1
  let expected_block = rest[5].parse_int() ?? -1
  let raw = rest[6]
  var info = model.DiskInfo(
    identifier: identifier,
    device_node: "",
    raw_node: raw,
    whole_disk: false,
    writable: false,
    internal: false,
    ejectable: false,
    removable: false,
    removable_media: false,
    removable_media_or_external: false,
    mounted: null,
    bus_protocol: "",
    media_name: "",
    media_type: "",
    total_size: expected_total,
    block_size: expected_block,
    solid_state: null,
    smart_status: "",
    transport_speed_mbps: null,
    transport_path: "",
    serial_number: "",
    transport_version: "",
    io_scheduler: "",
    partitions: [],
  )
  match backend.disk_info(kind, identifier) {
    Ok(current) => {
      info = current
    }
    Err(e) => {
      worker_fail(e.message)
    }
  }
  match backend.attachment_id(kind, identifier) {
    Ok(attachment) => {
      if attachment != expected_attachment {
        worker_fail(f"{identifier} changed identity since selection")
      }
    }
    Err(e) => {
      worker_fail(e.message)
    }
  }
  if info.total_size != expected_total or info.block_size != expected_block or info.raw_node != raw {
    worker_fail(f"{identifier} geometry changed since selection")
  }
  let target = safety.Target(info: info, attachment_id: expected_attachment)
  let qualify_verify_only = mode == "qualify" and rest.len() > 8 and rest[8] == "1"
  let writable_mode = mode != "scan" and mode != "bench" and mode != "probe" and !qualify_verify_only
  let handle = diskio.open_raw(fp"{raw}", writable: writable_mode, direct: kind == "linux")
  match handle {
    Err(e) => {
      worker_fail(f"cannot open {raw} for raw access: {e.message}")
    }
    Ok(h) => {
      let raw_path = fp"{raw}"
      defer {
        let _ = diskio.close(h)
      }
      if mode == "scan" or mode == "bench" {
        let unmount = rest.len() > 7 and rest[7] == "1"
        let partial = if rest.len() > 8 { rest[8] } else { "none" }
        let seconds = if rest.len() > 9 { rest[9].parse_int() ?? 30 } else { 30 }
        match backend.physical_disks(kind) {
          Ok(physical) => {
            let refusal = model.validate_readable(info, physical)
            if refusal != null {
              worker_fail(refusal)
            }
          }
          Err(e) => {
            worker_fail(e.message)
          }
        }
        let level = if unmount { "readable-unmounted" } else { "readable" }
        let suite = if mode == "scan" {
          workloads.scan_workloads(info.total_size, info.block_size)
        } else {
          workloads.read_benchmarks(seconds)
        }
        let keepid = start_keep_awake(kind)
        defer {
          stop_keep_awake(keepid)
        }
        var records: List[report.TestRecord] = []
        records = run_bench_workloads(kind, target, h, suite, level, true, records)
        stop_keep_awake(keepid)
        let passed = finish_suite(info, records)
        write_partial_or_fail(partial, info, records)
        let _ = diskio.close(h)
        if passed {
          exit 0
        }
        exit 1
      } else if mode == "qualify" {
        let seconds = if rest.len() > 7 { rest[7].parse_int() ?? 30 } else { 30 }
        let verify_only = rest.len() > 8 and rest[8] == "1"
        let sampled = rest.len() > 9 and rest[9] == "1"
        var nonce = bytes.zero(0)?
        if !verify_only {
          match integrity.fresh_nonce() {
            Ok(drawn) => {
              nonce = drawn
            }
            Err(e) => {
              worker_fail(e.message)
            }
          }
        }
        let partial = if rest.len() > 11 { rest[11] } else { "none" }
        match backend.physical_disks(kind) {
          Ok(physical) => {
            match backend.root_backing_disks(kind) {
              Ok(root) => {
                let refusal = model.validate_erasable(info, physical, root)
                if refusal != null {
                  worker_fail(refusal)
                }
              }
              Err(e) => {
                worker_fail(e.message)
              }
            }
          }
          Err(e) => {
            worker_fail(e.message)
          }
        }
        let extents = if sampled { sampled_extents(info) } else { full_extents(info) }
        let kind_name = if verify_only {
          if sampled { "verify-sampled" } else { "verify-only" }
        } else if sampled {
          "sampled-integrity"
        } else {
          "full-integrity"
        }
        let keepid = start_keep_awake(kind)
        defer {
          stop_keep_awake(keepid)
        }
        var records: List[report.TestRecord] = []
        var failed_early = false
        if !verify_only {
          let before = records.len()
          records = run_bench_workloads(kind, target, h, workloads.read_benchmarks(seconds), "unmounted", false, records)
          if records.len() > before and records[records.len() - 1].failure != null {
            failed_early = true
          }
          if !failed_early {
            records = run_bench_workloads(kind, target, h, workloads.write_benchmarks(seconds), "unmounted", false, records)
            if records.len() > 0 and records[records.len() - 1].failure != null {
              failed_early = true
            }
          }
        }
        if !failed_early {
          records = run_integrity_extents(kind, target, h, raw_path, extents, nonce, verify_only, kind_name, records)
        }
        var all_passed_before = true
        for rec in records {
          if rec.failure != null {
            all_passed_before = false
          }
        }
        if !verify_only and all_passed_before {
          worker_revalidate(kind, target, "unmounted")
          var flush_record = report.TestRecord(name: "flush-device-cache", elapsed_seconds: 0.0, failure: null, note: null, report: null)
          match backend.flush_device_cache(kind, raw_path) {
            Ok(flushed) => {
              if !flushed {
                flush_record = report.TestRecord(name: "flush-device-cache", elapsed_seconds: 0.0, failure: "device cache flush unconfirmed: unsupported by this device", note: null, report: null)
              }
            }
            Err(e) => {
              flush_record = report.TestRecord(name: "flush-device-cache", elapsed_seconds: 0.0, failure: e.message, note: null, report: null)
            }
          }
          records += [flush_record]
        }
        stop_keep_awake(keepid)
        let passed = finish_suite(info, records)
        write_partial_or_fail(partial, info, records)
        let _ = diskio.close(h)
        if passed {
          exit 0
        }
        exit 1
      } else if mode == "naive" {
        match backend.partition_ranges(kind, info.identifier) {
          Err(e) => {
            worker_fail(e.message)
          }
          Ok(partitions) => {
            match integrity.fresh_seed() {
              Err(e) => {
                worker_fail(e.message)
              }
              Ok(seed) => {
                match shred.plan_naive_ranges(info.total_size, info.block_size, partitions, seed) {
                  Err(e) => {
                    worker_fail(e.message)
                  }
                  Ok(ranges) => {
                    match shred.execute_naive(h, kind, target, ranges, raw_path, true) {
                      Err(e) => {
                        eprint f"ERROR: shredding stopped before completion: {e.message}"
                        exit 2
                      }
                      Ok(result) => {
                        worker_shred_notes(result)
                        if result.failure != null {
                          let failure = result.failure
                          if !(failure.starts_with("fsync failed") or failure.starts_with("device cache flush failed")) {
                            eprint f"ERROR: shredding stopped before completion: {failure}"
                          }
                          exit 2
                        }
                        print f"NAIVE SHRED COMPLETE: wrote {result.written} of {info.total_size} bytes. Data may be recoverable."
                      }
                    }
                  }
                }
              }
            }
          }
        }
      } else if mode == "overwrite" {
        match shred.execute_overwrite(h, kind, target, raw_path, true) {
          Err(e) => {
            eprint f"ERROR: shredding stopped before completion: {e.message}"
            exit 2
          }
          Ok(result) => {
            worker_shred_notes(result)
            if result.failure != null {
              eprint f"ERROR: shredding stopped before completion: {result.failure}"
              exit 2
            }
            if result.error_count > 0 {
              print f"SHRED FAILED: {result.error_count} write, flush, or read-back errors; do not trust this disk."
              exit 1
            }
            print f"SHRED VERIFIED: wrote and read back zeroes across {info.total_size} bytes."
          }
        }
      } else if mode == "probe" {
        match shred.probe_erase(h) {
          Err(e) => {
            eprint f"ERROR: {e.message}"
            exit 1
          }
          Ok(ata_run) => {
            for line in ata_run.lines {
              print $line
            }
            if ata_run.failure != null {
              eprint f"ERROR: {ata_run.failure}"
              exit 1
            }
          }
        }
      } else if mode == "erase" {
        match shred.run_enhanced_erase(h) {
          Err(e) => {
            eprint f"ERROR: {e.message}"
            exit 1
          }
          Ok(ata_run) => {
            for line in ata_run.lines {
              print $line
            }
            if ata_run.failure != null {
              eprint f"ERROR: {ata_run.failure}"
              exit 1
            }
          }
        }
      } else if mode == "recover" {
        match shred.run_recovery(h) {
          Err(e) => {
            eprint f"ERROR: {e.message}"
            exit 1
          }
          Ok(ata_run) => {
            for line in ata_run.lines {
              print $line
            }
            if ata_run.failure != null {
              eprint f"ERROR: {ata_run.failure}"
              exit 1
            }
          }
        }
      } else {
        worker_fail(f"unknown worker mode: {mode}")
      }
      let _ = diskio.close(h)
      exit 0
    }
  }
}

proc fixture_str_list(m: Map[Str, Any], key: Str) -> List[Str] {
  let v = m.get(key) ?? null
  v.require(List[Str]) ?? []
}

proc run_fixture(all: List[Str], fixture_index: Int) {
  let command = all[0]
  if command != "list" and command != "info" {
    eprint "usage: disk list|info [--fixture PATH] [DISK...]"
    exit 2
  }
  if fixture_index + 1 >= all.len() {
    eprint "usage: disk list|info [--fixture PATH] [DISK...]"
    exit 2
  }
  var identifiers: List[Str] = []
  for index in range(1, all.len()) {
    if index == fixture_index or index == fixture_index + 1 {
      continue
    }
    identifiers += [all[index]]
  }
  let fixture_path = fp"{all[fixture_index + 1]}"
  var text = ""
  match fixture_path.read_text() {
    Ok(t) => {
      text = t
    }
    Err(e) => {
      fail_with(e.message)
    }
  }
  var raw: Any = null
  match json.decode(text) {
    Ok(v) => {
      raw = v
    }
    Err(e) => {
      fail_with(e.message)
    }
  }
  let doc = raw.require(Map[Str, Any]) ?? {}
  let physical = fixture_str_list(doc, "physical")
  let root = fixture_str_list(doc, "root")
  let disks_raw = doc.get("disks") ?? null
  let disk_maps = disks_raw.require(List[Any]) ?? []
  var by_id: Map[model.DiskInfo] = {}
  for entry in disk_maps {
    match model.from_json(entry) {
      Ok(info) => {
        by_id = by_id.set(info.identifier, info)
      }
      Err(e) => {
        fail_with(e.message)
      }
    }
  }
  if command == "list" {
    let sorted_ids = physical |> sort()
    for id in sorted_ids {
      match by_id.get(id) {
        Ok(info) => {
          match model.format_disk(info) {
            Ok(line) => {
              print $line
            }
            Err(e) => {
              fail_with(e.message)
            }
          }
          let q = model.qualify_line(info, physical, root)
          print f"  qualify: {q}"
        }
        Err(_) => {}
      }
    }
    exit 0
  }
  var seen: List[Str] = []
  var normalized: List[Str] = []
  for raw_id in identifiers {
    match model.normalize_disk(raw_id) {
      Ok(identifier) => {
        if identifier in seen {
          fail_with(f"duplicate disk: {identifier}")
        }
        seen += [identifier]
        normalized += [identifier]
      }
      Err(e) => {
        fail_with(e.message)
      }
    }
  }
  for id in normalized {
    match by_id.get(id) {
      Ok(info) => {
        let refusal = model.validate_readable(info, physical)
        if refusal != null {
          fail_with(refusal)
        }
        print_info_lines(info)
        let q = model.qualify_line(info, physical, root)
        print f"qualify:    {q}"
        print ""
      }
      Err(_) => {
        fail_with(f"{id} is not a physical whole disk")
      }
    }
  }
  exit 0
}

on SIGHUP [process] {
  exit 129
}

on SIGINT [process] {
  exit 130
}

on SIGQUIT [process] {
  exit 131
}

on SIGTERM [process] {
  exit 143
}

var dispatch_args = args
if !dispatch_args.is_empty() and dispatch_args[0] == "--" {
  dispatch_args = dispatch_args[1..]
}

if dispatch_args.len() == 1 and dispatch_args[0] == "--help-top" {
  print_help(helptexts.HELP_TOP)
  exit 0
}

if !dispatch_args.is_empty() and dispatch_args[0] == "--run-worker" {
  worker_main(dispatch_args[1..])
  exit 2
}

var fixture_index = -1
for index in range(dispatch_args.len()) {
  if dispatch_args[index] == "--fixture" {
    fixture_index = index
  }
}
if fixture_index >= 0 {
  run_fixture(dispatch_args, fixture_index)
}

var command = List
var tokens: List[Str] = []
if dispatch_args.is_empty() {
  command = List
} else if dispatch_args[0] == "-h" or dispatch_args[0] == "--help" {
  print_help(helptexts.HELP_DISK)
  exit 0
} else if dispatch_args[0].starts_with("-") {
  var unknowns: List[Str] = []
  for token in dispatch_args {
    if token.starts_with("-") and token != "--" {
      unknowns += [token.split("=")[0]]
    } else {
      break
    }
  }
  fail_top_unknowns(unknowns)
} else if dispatch_args[0] == "info" {
  command = Info
  tokens = dispatch_args[1..]
} else if dispatch_args[0] == "scan" {
  command = Scan
  tokens = dispatch_args[1..]
} else if dispatch_args[0] == "bench" {
  command = Bench
  tokens = dispatch_args[1..]
} else if dispatch_args[0] == "qualify" {
  command = Qualify
  tokens = dispatch_args[1..]
} else if dispatch_args[0] == "shred" {
  command = Shred
  tokens = dispatch_args[1..]
} else {
  fail_usage(helptexts.USAGE_DISK, "tool disk", f"argument disk_command: invalid choice: '{dispatch_args[0]}' (choose from 'info', 'scan', 'bench', 'qualify', 'shred')")
}

let parsed = parse_args(command, tokens)
let kind = platform_wire(platform_kind())
if command == List {
  run_list(kind)
} else if command == Info {
  run_info(kind, parsed)
} else if command == Scan or command == Bench {
  run_read_only(kind, parsed)
} else if command == Qualify {
  run_qualify(kind, parsed)
} else {
  run_shred(kind, parsed)
}
