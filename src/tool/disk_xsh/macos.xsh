##! macOS backend: diskutil and ioreg plist parsers plus live commands.
##! Pure parsers mirror tool.disk.macos exactly; live commands convert
##! plist output with plutil and decode it at this boundary.

use model
use safety

const DISKUTIL = p"/usr/sbin/diskutil"
const IOREG = p"/usr/sbin/ioreg"
const PLUTIL = p"/usr/bin/plutil"
const SUDO = p"/usr/bin/sudo"

pure map_str(m: Map[Str, Any], key: Str) -> Str? {
  let v = m.get(key) ?? null
  match v.require(Str) {
    Ok(s) => s,
    Err(_) => null,
  }
}

pure leading_digits(s: Str) -> Int {
  var n = 0
  var done = false
  for i in range(s.byte_len()) {
    if !done and s[i..i + 1] in "0123456789" {
      n += 1
    } else {
      done = true
    }
  }
  n
}

pure all_digits(s: Str) -> Bool {
  s != "" and leading_digits(s) == s.byte_len()
}

## Maps an APFS identifier to its whole disk, or null when malformed.
export pure whole_disk_for_apfs_identifier(value: Str) -> Str? {
  if !value.starts_with("disk") {
    return null
  }
  var i = 4
  let d = leading_digits(value[i..])
  if d == 0 {
    return null
  }
  i += d
  while i < value.byte_len() {
    if value[i..i + 1] != "s" {
      return null
    }
    let digits = leading_digits(value[i + 1..])
    if digits == 0 {
      return null
    }
    i += 1 + digits
  }
  value[..4 + d]
}

pure unique_append(list: List[Str], value: Str) -> List[Str] {
  if value in list {
    list
  } else {
    list + [value]
  }
}

## Resolves root-backing whole disks from decoded root and APFS lists.
export pure root_backing_from_plists(root_raw: Any, apfs_raw: Any) -> List[Str] {
  let root_r = root_raw.require(Map[Str, Any])
  match root_r {
    Err(_) => [],
    Ok(root) => {
      let root_id = map_str(root, "DeviceIdentifier")
      let parent = map_str(root, "ParentWholeDisk")
      let container_ref = map_str(root, "APFSContainerReference")
      if container_ref != null {
        if apfs_raw == null {
          return []
        }
        let apfs_r = apfs_raw.require(Map[Str, Any])
        match apfs_r {
          Err(_) => [],
          Ok(apfs) => {
            let containers_v = apfs.get("Containers") ?? null
            match containers_v.require(List[Any]) {
              Err(_) => [],
              Ok(containers) => {
                for container in containers {
                  let cm = container.require(Map[Str, Any])
                  match cm {
                    Err(_) => {}
                    Ok(cmap) => {
                      var volume_ids: List[Str] = []
                      let vols_v = cmap.get("Volumes") ?? null
                      match vols_v.require(List[Any]) {
                        Ok(vols) => {
                          for volume in vols {
                            match volume.require(Map[Str, Any]) {
                              Ok(vm) => {
                                let vid = map_str(vm, "DeviceIdentifier")
                                if vid != null {
                                  volume_ids += [vid]
                                }
                              }
                              Err(_) => {}
                            }
                          }
                        }
                        Err(_) => {}
                      }
                      let cref = map_str(cmap, "ContainerReference")
                      let root_in = root_id != null and root_id in volume_ids
                      if !(cref == container_ref or root_in) {
                        continue
                      }
                      let stores_v = cmap.get("PhysicalStores") ?? null
                      match stores_v.require(List[Any]) {
                        Err(_) => {
                          return []
                        }
                        Ok(stores) => {
                          var result: List[Str] = []
                          for store in stores {
                            let sm = store.require(Map[Str, Any])
                            match sm {
                              Err(_) => {
                                return []
                              }
                              Ok(smap) => {
                                let sid = map_str(smap, "DeviceIdentifier")
                                let whole = if sid == null { null } else { whole_disk_for_apfs_identifier(sid) }
                                if whole == null {
                                  return []
                                }
                                result = unique_append(result, whole)
                              }
                            }
                          }
                          return result
                        }
                      }
                    }
                  }
                }
                []
              }
            }
          }
        }
      } else if parent != null {
        let whole = whole_disk_for_apfs_identifier(parent)
        if whole == null { [] } else { [whole] }
      } else if root_id != null {
        let whole = whole_disk_for_apfs_identifier(root_id)
        if whole == null { [] } else { [whole] }
      } else {
        []
      }
    }
  }
}

pure ioreg_entries(raw: Any) -> List[Map[Str, Any]] {
  match raw.require(List[Any]) {
    Err(_) => [],
    Ok(items) => {
      var out: List[Map[Str, Any]] = []
      for item in items {
        match item.require(Map[Str, Any]) {
          Ok(m) => {
            out += [m]
          }
          Err(_) => {}
        }
      }
      out
    }
  }
}

## Reads the single whole-disk I/O Registry ID, failing closed otherwise.
export pure registry_entry_from_ioreg(raw: Any, identifier: Str) -> Result[Int, Error] {
  var matches: List[Int] = []
  var bad = false
  for entry in ioreg_entries(raw) {
    let name = map_str(entry, "BSD Name")
    let whole_v = entry.get("Whole") ?? null
    let whole = whole_v.require(Bool) ?? false
    if name == identifier and whole {
      let id_v = entry.get("IORegistryEntryID") ?? null
      match id_v.require(Int) {
        Ok(n) => {
          matches += [n]
        }
        Err(_) => {
          bad = true
        }
      }
    }
  }
  if bad or matches.len() != 1 {
    return Err(safety.SafetyError.Refused(f"could not determine the I/O Registry identity of {identifier}"))
  }
  matches[0]
}

## Reads direct-slice partition ranges from decoded ioreg output.
export pure partition_ranges_from_ioreg(raw: Any, identifier: Str) -> Result[List[safety.Range], Error] {
  match raw.require(List[Any]) {
    Err(_) => Err(safety.SafetyError.Refused("invalid IOMedia list")),
    Ok(_) => {
      var out: List[safety.Range] = []
      for entry in ioreg_entries(raw) {
        let name = map_str(entry, "BSD Name") ?? ""
        let prefix = f"{identifier}s"
        if name.starts_with(prefix) and all_digits(name[prefix.byte_len()..]) {
          let base_v = entry.get("Base") ?? null
          let size_v = entry.get("Size") ?? null
          match base_v.require(Int) {
            Err(_) => {
              return Err(safety.SafetyError.Refused(f"cannot determine partition geometry for {name}"))
            }
            Ok(base) => match size_v.require(Int) {
              Err(_) => {
                return Err(safety.SafetyError.Refused(f"cannot determine partition geometry for {name}"))
              }
              Ok(size) => {
                out += [safety.Range(start: base, size: size)]
              }
            },
          }
        }
      }
      Ok(out)
    }
  }
}

proc plist_json(argv: List[Str]) -> Result[Any, Error] {
  let xml = run.text @argv
  let converted = tempdir dir {
    let input = dir / "input.plist"
    input.write(xml)?
    run.text $PLUTIL -convert json -o - $input
  }?
  json.decode(converted)?
}

## Returns the decoded diskutil info document for one disk.
export proc disk_info_raw(identifier: Str) -> Result[Any, Error] {
  let argv = [DISKUTIL.display(), "info", "-plist", identifier]
  plist_json(argv)
}

## Returns the typed description of one disk.
export proc disk_info(identifier: Str) -> Result[model.DiskInfo, Error] {
  let raw = disk_info_raw(identifier)?
  model.from_json(raw)
}

## Returns the physical whole-disk identifiers.
export proc physical_disks() -> Result[List[Str], Error] {
  let argv = [DISKUTIL.display(), "list", "-plist", "physical"]
  let raw = plist_json(argv)?
  safety.physical_from_list(raw)
}

## Returns the decoded all-disks list document for mounted checks.
export proc disk_list_raw() -> Result[Any, Error] {
  let argv = [DISKUTIL.display(), "list", "-plist"]
  plist_json(argv)
}

## Returns the whole disks backing the running root, fail-closed.
export proc root_backing_disks() -> Result[List[Str], Error] {
  let root_argv = [DISKUTIL.display(), "info", "-plist", "/"]
  let root = plist_json(root_argv)?
  var apfs: Any = null
  match root.require(Map[Str, Any]) {
    Ok(rmap) => {
      if map_str(rmap, "APFSContainerReference") != null {
        let apfs_argv = [DISKUTIL.display(), "apfs", "list", "-plist"]
        apfs = plist_json(apfs_argv)?
      }
    }
    Err(_) => {}
  }
  root_backing_from_plists(root, apfs)
}

## Returns the I/O Registry ID of one whole-disk attachment.
export proc registry_entry_id(identifier: Str) -> Result[Int, Error] {
  let argv = [IOREG.display(), "-a", "-r", "-c", "IOMedia", "-d", "1"]
  let raw = plist_json(argv)?
  registry_entry_from_ioreg(raw, identifier)
}

## Returns direct partition ranges for one whole disk.
export proc partition_ranges(identifier: Str) -> Result[List[safety.Range], Error] {
  let argv = [IOREG.display(), "-a", "-r", "-c", "IOMedia", "-d", "1"]
  let raw = plist_json(argv)?
  partition_ranges_from_ioreg(raw, identifier)
}

## Refreshes cached sudo credentials, failing closed on denial.
export proc validate_sudo() -> Result[Unit, Error] {
  let status = run.status $SUDO -v
  if !status.ok {
    return Err(safety.SafetyError.Refused("sudo authentication failed"))
  }
  Ok()
}

## Unmounts every volume on one device node under sudo.
export proc unmount_disk(device_node: Str) -> Result[Unit, Error] {
  validate_sudo()?
  let argv = [SUDO.display(), "-n", DISKUTIL.display(), "unmountDisk", device_node]
  let status = run.status @argv
  if !status.ok {
    return Err(safety.SafetyError.Refused(f"could not unmount {device_node}"))
  }
  Ok()
}

## True when the path exists as a character device.
export proc is_raw_device(path: Path) -> Result[Bool, Error] {
  let st = fs.stat(path)?
  st.kind == "char" or st.kind == "character"
}
