##! Platform dispatch shared by the entry and destructive executors.
##! Kind strings are "macos" and "linux" as resolved by the entry.

use disk_linux
use macos
use model
use safety

## Returns the typed description of one disk on the live platform.
export proc disk_info(kind: Str, identifier: Str) -> Result[model.DiskInfo, Error] {
  if kind == "macos" {
    macos.disk_info(identifier)
  } else {
    disk_linux.disk_info_from_sysfs(identifier, p"/sys/block", null, null)
  }
}

## Returns the per-attachment identity of one disk.
export proc attachment_id(kind: Str, identifier: Str) -> Result[Int, Error] {
  if kind == "macos" {
    macos.registry_entry_id(identifier)
  } else {
    disk_linux.registry_entry_id(identifier, p"/sys/block")
  }
}

## Lists physical whole-disk identifiers on the live platform.
export proc physical_disks(kind: Str) -> Result[List[Str], Error] {
  if kind == "macos" {
    macos.physical_disks()
  } else {
    disk_linux.physical_names(p"/sys/block")
  }
}

## Resolves disks backing the running root, fail-closed when empty.
export proc root_backing_disks(kind: Str) -> Result[List[Str], Error] {
  if kind == "macos" {
    let backing = macos.root_backing_disks()?
    if backing.is_empty() {
      return Err(safety.SafetyError.Refused("cannot prove which physical disk backs the running root filesystem"))
    }
    Ok(backing)
  } else {
    let text = p"/proc/mounts".read_text() ?? ""
    let backing = disk_linux.root_backing_from_mounts(text)
    if backing.is_empty() {
      return Err(safety.SafetyError.Refused("cannot prove which physical disk backs the running root filesystem"))
    }
    Ok(backing)
  }
}

## Lists mounted volumes on one whole disk, fail-closed.
export proc mounted_volumes(kind: Str, identifier: Str) -> Result[List[Str], Error] {
  if kind == "macos" {
    let raw = macos.disk_list_raw()?
    safety.mounted_volumes_from_list(raw, identifier)
  } else {
    let text = p"/proc/mounts".read_text() ?? ""
    disk_linux.mounted_volumes(identifier, p"/sys/block", disk_linux.parse_mounts(text))
  }
}

## Unmounts every volume on one device node.
export proc unmount_disk(kind: Str, device_node: Str) -> Result[Unit, Error] {
  if kind == "macos" {
    macos.unmount_disk(device_node)
  } else {
    disk_linux.unmount_disk(device_node, p"/sys/block")
  }
}

## Returns direct partition ranges for one whole disk.
export proc partition_ranges(kind: Str, identifier: Str) -> Result[List[safety.Range], Error] {
  if kind == "macos" {
    macos.partition_ranges(identifier)
  } else {
    disk_linux.partition_ranges(identifier, p"/sys/block")
  }
}

pure flush_unsupported(message: Str) -> Bool {
  "Inappropriate ioctl" in message or "Operation not supported" in message or "not supported" in message
}

## Flushes the device cache. Returns false when the device has no such
## command; other host failures are errors. macOS raw-node flush needs
## DKIOCSYNCHRONIZECACHE, which the pinned runtime cannot issue yet, so
## macOS reports unsupported until that guarded ioctl exists upstream.
export proc flush_device_cache(kind: Str, raw_path: Path) -> Result[Bool, Error] {
  if kind == "linux" {
    match linux.blockdev_flush(raw_path) {
      Ok(_) => Ok(true),
      Err(e) => {
        if flush_unsupported(e.message) {
          Ok(false)
        } else {
          Err(safety.SafetyError.Refused(f"could not flush {raw_path.display()}"))
        }
      }
    }
  } else {
    Ok(false)
  }
}
