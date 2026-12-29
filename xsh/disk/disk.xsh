use disk_linux
use macos
use model
use safety

proc fail_with(message: Str) {
  eprint f"ERROR: {message}"
  exit 2
}

proc fixture_str_list(m: Map[Str, Any], key: Str) -> List[Str] {
  let v = m.get(key) ?? null
  v.require(List[Str]) ?? []
}

proc print_targets(targets: List[safety.Target], physical: List[Str], root: List[Str]) {
  for target in targets {
    let info = target.info
    let lines = model.info_lines(info)?
    for line in lines {
      print $line
    }
    let q = model.qualify_line(info, physical, root)
    print f"qualify:    {q}"
    print ""
  }
}

proc platform_kind() -> Result[Str, Error] {
  let uname = system.uname()?
  if uname.sysname == "Linux" {
    return Ok("linux")
  }
  if uname.sysname == "Darwin" {
    let version = (run.text sw_vers -productVersion).trim()
    if version == "" {
      return Err(safety.SafetyError.Refused("could not determine macOS version; tool requires macOS 26+"))
    }
    let major_text = version.split(".")[0]
    match major_text.parse_int() {
      Ok(major) => {
        if major < 26 {
          return Err(safety.SafetyError.Refused(f"tool requires macOS 26+; found macOS {version}"))
        }
        return Ok("macos")
      }
      Err(_) => {
        return Err(safety.SafetyError.Refused(f"could not parse macOS version '{version}'; tool requires macOS 26+"))
      }
    }
  }
  Err(safety.SafetyError.Refused(f"tool disk requires macOS 26+ or Linux; found {uname.sysname}"))
}

proc live_disk_info(kind: Str, identifier: Str) -> Result[model.DiskInfo, Error] {
  if kind == "macos" {
    macos.disk_info(identifier)
  } else {
    disk_linux.disk_info_from_sysfs(identifier, p"/sys/block", null, null)
  }
}

proc live_attachment(kind: Str, identifier: Str) -> Result[Int, Error] {
  if kind == "macos" {
    macos.registry_entry_id(identifier)
  } else {
    disk_linux.registry_entry_id(identifier, p"/sys/block")
  }
}

proc live_physical(kind: Str) -> Result[List[Str], Error] {
  if kind == "macos" {
    macos.physical_disks()
  } else {
    disk_linux.physical_names(p"/sys/block")
  }
}

proc live_root(kind: Str) -> Result[List[Str], Error] {
  if kind == "macos" {
    macos.root_backing_disks()
  } else {
    let text = p"/proc/mounts".read_text() ?? ""
    Ok(disk_linux.root_backing_from_mounts(text))
  }
}

if args.is_empty() {
  eprint "usage: disk list|info [--fixture PATH] [DISK...]"
  exit 2
}
let command = args[0]
var fixture: Path? = null
var rest: List[Str] = []
var i = 1
while i < args.len() {
  if args[i] == "--fixture" {
    if i + 1 >= args.len() {
      eprint "usage: disk list|info [--fixture PATH] [DISK...]"
      exit 2
    }
    fixture = fp"{args[i + 1]}"
    i += 2
  } else {
    rest += [args[i]]
    i += 1
  }
}
if !(command == "list" or command == "info") {
  eprint "usage: disk list|info [--fixture PATH] [DISK...]"
  exit 2
}

var identifiers: List[Str] = []
if command == "info" {
  for value in rest {
    match model.normalize_disk(value) {
      Ok(id) => {
        identifiers += [id]
      }
      Err(e) => {
        fail_with(e.message)
      }
    }
  }
  var seen: List[Str] = []
  for id in identifiers {
    if id in seen {
      fail_with(f"duplicate disk: {id}")
    }
    seen += [id]
  }
}

var targets: List[safety.Target] = []
var physical: List[Str] = []
var root: List[Str] = []

if fixture != null {
  let fixture_path = fixture
  let text = fixture_path.read_text()?
  let raw = json.decode(text)?
  let doc = raw.require(Map[Str, Any])?
  physical = fixture_str_list(doc, "physical")
  root = fixture_str_list(doc, "root")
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
      let found = by_id.get(id)
      match found {
        Ok(info) => {
          let line = model.format_disk(info)?
          print $line
          let q = model.qualify_line(info, physical, root)
          print f"  qualify: {q}"
        }
        Err(_) => {}
      }
    }
    exit 0
  }
  for id in identifiers {
    match by_id.get(id) {
      Ok(info) => {
        let refusal = model.validate_readable(info, physical)
        if refusal != null {
          fail_with(refusal)
        }
        targets += [safety.Target(info: info, attachment_id: 0)]
      }
      Err(_) => {
        fail_with(f"{id} is not a physical whole disk")
      }
    }
  }
} else {
  match platform_kind() {
    Err(e) => {
      fail_with(e.message)
    }
    Ok(kind) => {
      match live_physical(kind) {
        Err(e) => {
          fail_with(e.message)
        }
        Ok(listed) => {
          physical = listed
        }
      }
      match live_root(kind) {
        Err(e) => {
          fail_with(e.message)
        }
        Ok(backing) => {
          root = backing
        }
      }
      if root.is_empty() {
        fail_with("cannot prove which physical disk backs the running root filesystem")
      }
      if command == "list" {
        let sorted_ids = physical |> sort()
        for id in sorted_ids {
          match live_disk_info(kind, id) {
            Ok(info) => {
              let line = model.format_disk(info)?
              print $line
              let q = model.qualify_line(info, physical, root)
              print f"  qualify: {q}"
            }
            Err(e) => {
              eprint f"Skipping {id}: {e.message}"
            }
          }
        }
        exit 0
      }
      for id in identifiers {
        var attachment_id = 0
        match live_attachment(kind, id) {
          Err(e) => {
            fail_with(e.message)
          }
          Ok(n) => {
            attachment_id = n
          }
        }
        match live_disk_info(kind, id) {
          Err(e) => {
            fail_with(e.message)
          }
          Ok(info) => {
            let refusal = model.validate_readable(info, physical)
            if refusal != null {
              fail_with(refusal)
            }
            targets += [safety.Target(info: info, attachment_id: attachment_id)]
          }
        }
      }
    }
  }
}

print_targets(targets, physical, root)
exit 0
