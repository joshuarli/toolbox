##! Attachment-bound safety: identity comparison, mounted-volume proof
##! and physical-list parsing shared by both platform backends. Every
##! check fails closed with the Python refusal messages.

use model

## A refusal with the exact message the Python command prints.
export error SafetyError = Refused(message: Str)

## One selected attachment: the description plus its per-attachment ID.
export type Target = {info: model.DiskInfo, attachment_id: Int}

## A byte range of one partition.
export type Range = {start: Int, size: Int}

pure same_identity(a: model.DiskInfo, b: model.DiskInfo) -> Bool {
  a.identifier == b.identifier and a.device_node == b.device_node and a.total_size == b.total_size and a.block_size == b.block_size and a.media_name == b.media_name and a.bus_protocol == b.bus_protocol and a.internal == b.internal and a.ejectable == b.ejectable and a.removable == b.removable
}

## Returns the refusal when the attachment changed since selection.
export pure check_same_disk(expected: Target, current: model.DiskInfo, attachment_id: Int) -> Str? {
  if attachment_id != expected.attachment_id or !same_identity(expected.info, current) {
    return f"{expected.info.identifier} is no longer the disk that was selected"
  }
  null
}

pure entries_of(value: Any, kind: Str) -> Result[List[Map[Str, Any]], Error] {
  let message = f"the backend returned an unreadable {kind} list; cannot prove what is mounted"
  match value.require(List[Any]) {
    Err(_) => Err(SafetyError.Refused(message)),
    Ok(items) => {
      var out: List[Map[Str, Any]] = []
      var bad = false
      for item in items {
        match item.require(Map[Str, Any]) {
          Ok(m) => {
            out += [m]
          }
          Err(_) => {
            bad = true
          }
        }
      }
      if bad {
        Err(SafetyError.Refused(message))
      } else {
        Ok(out)
      }
    }
  }
}

pure mountpoint_present(m: Map[Str, Any]) -> Bool {
  let v = m.get("MountPoint") ?? null
  match v.require(Str) {
    Ok(s) => s != "",
    Err(_) => match v.require(Bool) {
      Ok(b) => b,
      Err(_) => false,
    },
  }
}

pure identifier_text(m: Map[Str, Any]) -> Str {
  let v = m.get("DeviceIdentifier") ?? null
  match v.require(Str) {
    Ok(s) => s,
    Err(_) => "None",
  }
}

pure identifier_str(m: Map[Str, Any]) -> Str {
  let v = m.get("DeviceIdentifier") ?? null
  v.require(Str) ?? ""
}

## Lists mounted partitions and APFS volumes on one whole disk from a
## decoded disk-list document, failing closed on unreadable evidence.
export pure mounted_volumes_from_list(raw: Any, identifier: Str) -> Result[List[Str], Error] {
  let top_r = raw.require(Map[Str, Any])
  match top_r {
    Err(_) => Err(SafetyError.Refused("the backend returned an unreadable disk list; cannot prove what is mounted")),
    Ok(top) => {
      let disks_r = entries_of(top.get("AllDisksAndPartitions") ?? null, "disk")
      match disks_r {
        Err(e) => Err(e),
        Ok(disks) => {
          var present = false
          for disk in disks {
            if identifier_str(disk) == identifier {
              present = true
            }
          }
          if !present {
            return Err(SafetyError.Refused(f"the backend did not list {identifier}; cannot prove what is mounted"))
          }
          var volumes: List[Map[Str, Any]] = []
          for disk in disks {
            if identifier_str(disk) == identifier {
              volumes += [disk]
              let parts_r = entries_of(disk.get("Partitions") ?? [], "partition")
              match parts_r {
                Err(e) => {
                  return Err(e)
                }
                Ok(parts) => {
                  volumes += parts
                }
              }
            }
            let stores_r = entries_of(disk.get("APFSPhysicalStores") ?? [], "APFS store")
            match stores_r {
              Err(e) => {
                return Err(e)
              }
              Ok(stores) => {
                for store in stores {
                  let sid_raw = store.get("DeviceIdentifier") ?? null
                  let sid = sid_raw.require(Str) ?? ""
                  let whole = model.whole_disk_for_identifier(sid)
                  if whole == null {
                    return Err(SafetyError.Refused("the backend returned an unreadable APFS store; cannot prove what is mounted"))
                  }
                  if whole == identifier {
                    let vols_r = entries_of(disk.get("APFSVolumes") ?? null, "APFS volume")
                    match vols_r {
                      Err(e) => {
                        return Err(e)
                      }
                      Ok(vols) => {
                        volumes += vols
                      }
                    }
                  }
                }
              }
            }
          }
          var out: List[Str] = []
          for volume in volumes {
            if mountpoint_present(volume) {
              out += [identifier_text(volume)]
            }
          }
          Ok(out)
        }
      }
    }
  }
}

## Parses the physical whole-disk list, failing closed when absent.
export pure physical_from_list(raw: Any) -> Result[List[Str], Error] {
  let top_r = raw.require(Map[Str, Any])
  match top_r {
    Err(_) => Err(SafetyError.Refused("the backend did not return the physical WholeDisks list")),
    Ok(top) => {
      let v = top.get("WholeDisks") ?? null
      match v.require(List[Any]) {
        Err(_) => Err(SafetyError.Refused("the backend did not return the physical WholeDisks list")),
        Ok(items) => {
          var out: List[Str] = []
          for item in items {
            match item.require(Str) {
              Ok(s) => {
                out += [s]
              }
              Err(_) => {}
            }
          }
          if out.is_empty() {
            Err(SafetyError.Refused("the backend reported no physical whole disks"))
          } else {
            Ok(out)
          }
        }
      }
    }
  }
}

## Returns the refusal when raw access is not proven unmounted.
export pure check_unmounted(info: model.DiskInfo, mounted: List[Str]) -> Str? {
  if info.mounted != false {
    return f"{info.identifier} is not proven unmounted; refusing raw access"
  }
  if !mounted.is_empty() {
    return f"{info.identifier} has mounted volumes ({mounted.join(separator: ", ")}); refusing raw access"
  }
  null
}

## Joins identifiers for refusal messages.
export pure join_ids(ids: List[Str]) -> Str {
  ids.join(separator: ", ")
}
