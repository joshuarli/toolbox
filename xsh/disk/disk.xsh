use model

proc fail_with(message: Str) {
  eprint f"ERROR: {message}"
  exit 2
}

proc fixture_str_list(m: Map[Str, Any], key: Str) -> List[Str] {
  let v = m.get(key) ?? null
  v.require(List[Str]) ?? []
}

if args.len() == 0 {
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
    fixture = Path(args[i + 1])
    i += 2
  } else {
    rest += [args[i]]
    i += 1
  }
}
var fixture_path = Path("")
if fixture != null {
  fixture_path = fixture
} else {
  eprint "usage: disk list|info [--fixture PATH] [DISK...]"
  exit 2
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

let text = fixture_path.read_text()?
let raw = json.decode(text)?
let doc = raw.require(Map[Str, Any])?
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

var targets: List[model.DiskInfo] = []
for id in identifiers {
  match by_id.get(id) {
    Ok(info) => {
      let refusal = model.validate_readable(info, physical)
      if refusal != null {
        fail_with(refusal)
      }
      targets += [info]
    }
    Err(_) => {
      fail_with(f"{id} is not a physical whole disk")
    }
  }
}
for info in targets {
  let lines = model.info_lines(info)?
  for line in lines {
    print $line
  }
  let q = model.qualify_line(info, physical, root)
  print f"qualify:    {q}"
  print ""
}
exit 0
