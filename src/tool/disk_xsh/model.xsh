##! Disk description model: typed parsing, safety validation and formatting
##! mirroring tool.disk.core. Pure parsing and formatting live here; platform
##! backends and workload execution live in sibling modules.

## Errors reported with the Python messages callers already see.
export error ModelError = Invalid(message: Str)

## One partition or APFS volume slice of a whole disk.
export type PartitionInfo = {
  identifier: Str,
  size: Int,
  mountpoint: Str,
  filesystem: Str,
}

## A whole-disk description with typed geometry, identity and tri-state flags.
export type DiskInfo = {
  identifier: Str,
  device_node: Str,
  raw_node: Str,
  whole_disk: Bool,
  writable: Bool,
  internal: Bool?,
  ejectable: Bool?,
  removable: Bool?,
  removable_media: Bool?,
  removable_media_or_external: Bool?,
  mounted: Bool?,
  bus_protocol: Str,
  media_name: Str,
  media_type: Str,
  total_size: Int,
  block_size: Int,
  solid_state: Bool?,
  smart_status: Str,
  transport_speed_mbps: Float?,
  transport_path: Str,
  serial_number: Str,
  transport_version: Str,
  io_scheduler: Str,
  partitions: List[PartitionInfo],
}

pure field_str(m: Map[Str, Any], key: Str) -> Str {
  let v = m.get(key) ?? null
  v.require(Str) ?? ""
}

pure field_bool(m: Map[Str, Any], key: Str) -> Bool {
  let v = m.get(key) ?? null
  v.require(Bool) ?? false
}

pure field_tri(m: Map[Str, Any], key: Str) -> Bool? {
  let v = m.get(key) ?? null
  match v.require(Bool) {
    Ok(b) => b,
    Err(_) => null,
  }
}

pure field_int(m: Map[Str, Any], key: Str) -> Int {
  let v = m.get(key) ?? null
  match v.require(Int) {
    Ok(n) => n,
    Err(_) => 0,
  }
}

pure field_num(m: Map[Str, Any], key: Str) -> Float? {
  let v = m.get(key) ?? null
  match v.require(Float) {
    Ok(f) => f,
    Err(_) => match v.require(Int) {
      Ok(n) => n.float(),
      Err(_) => null,
    },
  }
}

pure partitions_of(m: Map[Str, Any]) -> List[PartitionInfo] {
  let v = m.get("Partitions") ?? null
  let raw = v.require(List[Any]) ?? []
  var out: List[PartitionInfo] = []
  for entry in raw {
    let r = entry.require(Map[Str, Any])
    match r {
      Ok(em) => {
        out += [PartitionInfo(
          identifier: field_str(em, "DeviceIdentifier"),
          size: field_int(em, "Size"),
          mountpoint: field_str(em, "MountPoint"),
          filesystem: field_str(em, "FilesystemType"),
        )]
      }
      Err(_) => {}
    }
  }
  out
}

## Parses one backend description map with the Python defaults for absent fields.
export pure from_json(raw: Any) -> Result[DiskInfo, Error] {
  let r = raw.require(Map[Str, Any])
  match r {
    Err(e) => Err(e),
    Ok(m) => {
      let identifier = field_str(m, "DeviceIdentifier")
      if identifier == "" {
        return Err(ModelError.Invalid("disk description is missing DeviceIdentifier"))
      }
      var device_node = field_str(m, "DeviceNode")
      if device_node == "" {
        device_node = f"/dev/{identifier}"
      }
      var raw_node = field_str(m, "RawNode")
      if raw_node == "" {
        raw_node = f"/dev/r{identifier}"
      }
      var total_size = field_int(m, "TotalSize")
      if total_size == 0 {
        total_size = field_int(m, "Size")
      }
      let mounted_raw = m.get("Mounted") ?? null
      var mounted: Bool? = mounted_raw.require(Bool) ?? null
      if mounted == null {
        let mp = m.get("MountPoint") ?? null
        match mp.require(Str) {
          Ok(s) => {
            mounted = s != ""
          }
          Err(_) => {}
        }
      }
      Ok(DiskInfo(
        identifier: identifier,
        device_node: device_node,
        raw_node: raw_node,
        whole_disk: field_bool(m, "WholeDisk"),
        writable: field_bool(m, "Writable") and field_bool(m, "WritableMedia"),
        internal: field_tri(m, "Internal"),
        ejectable: field_tri(m, "Ejectable"),
        removable: field_tri(m, "Removable"),
        removable_media: field_tri(m, "RemovableMedia"),
        removable_media_or_external: field_tri(m, "RemovableMediaOrExternalDevice"),
        mounted: mounted,
        bus_protocol: field_str(m, "BusProtocol"),
        media_name: field_str(m, "MediaName"),
        media_type: field_str(m, "MediaType"),
        total_size: total_size,
        block_size: field_int(m, "DeviceBlockSize"),
        solid_state: field_tri(m, "SolidState"),
        smart_status: field_str(m, "SMARTStatus"),
        transport_speed_mbps: field_num(m, "TransportSpeedMbps"),
        transport_path: field_str(m, "TransportPath"),
        serial_number: field_str(m, "SerialNumber"),
        transport_version: field_str(m, "TransportVersion"),
        io_scheduler: field_str(m, "IOScheduler"),
        partitions: partitions_of(m),
      ))
    }
  }
}

pure all_digits(s: Str) -> Bool {
  if s == "" {
    return false
  }
  var ok = true
  for i in range(s.byte_len()) {
    if !(s[i..i + 1] in "0123456789") {
      ok = false
    }
  }
  ok
}

pure all_letters(s: Str) -> Bool {
  if s == "" {
    return false
  }
  var ok = true
  for i in range(s.byte_len()) {
    let c = s[i..i + 1]
    let lower = c in "abcdefghijklmnopqrstuvwxyz"
    let upper = c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    if !(lower or upper) {
      ok = false
    }
  }
  ok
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

const PARTITION_MSG = "target must be a whole disk, not a partition (use the whole-disk identifier, e.g. diskN or sdb)"
const INVALID_MSG = "target must be a whole disk identifier: diskN, sdb, nvme0n1, mmcblk0 or /dev/<identifier>"

## Normalizes a whole-disk identifier or returns the Python refusal message.
export pure normalize_disk(value: Str) -> Result[Str, Error] {
  var rest = value.trim()
  if rest.starts_with("/dev/") {
    rest = rest[5..]
  }
  if rest.starts_with("disk") {
    let rem = rest[4..]
    if all_digits(rem) {
      return Ok(rest)
    }
    let d = leading_digits(rem)
    if d > 0 and rem[d..d + 1] == "s" and all_digits(rem[d + 1..]) {
      return Err(ModelError.Invalid(PARTITION_MSG))
    }
    return Err(ModelError.Invalid(INVALID_MSG))
  }
  if rest.starts_with("nvme") {
    let rem = rest[4..]
    let d1 = leading_digits(rem)
    var shape_ok = d1 > 0
    var tail = ""
    if shape_ok {
      let after = rem[d1..]
      shape_ok = after.starts_with("n")
      if shape_ok {
        let rem2 = after[1..]
        let d2 = leading_digits(rem2)
        shape_ok = d2 > 0
        tail = rem2[d2..]
      }
    }
    if shape_ok and tail == "" {
      return Ok(rest)
    }
    if shape_ok and tail.starts_with("p") and all_digits(tail[1..]) {
      return Err(ModelError.Invalid(PARTITION_MSG))
    }
    return Err(ModelError.Invalid(INVALID_MSG))
  }
  if rest.starts_with("mmcblk") {
    let rem = rest[6..]
    if all_digits(rem) {
      return Ok(rest)
    }
    let d = leading_digits(rem)
    if d > 0 and rem[d..d + 1] == "p" and all_digits(rem[d + 1..]) {
      return Err(ModelError.Invalid(PARTITION_MSG))
    }
    return Err(ModelError.Invalid(INVALID_MSG))
  }
  for prefix in ["xvd", "sd", "vd"] {
    if rest.starts_with(prefix) {
      let rem = rest[prefix.byte_len()..]
      if all_letters(rem) {
        return Ok(rest)
      }
      var split = 0
      var done = false
      for i in range(rem.byte_len()) {
        let c = rem[i..i + 1]
        let is_letter = (c in "abcdefghijklmnopqrstuvwxyz") or (c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        if !done and is_letter {
          split = i + 1
        } else {
          done = true
        }
      }
      if split > 0 and all_digits(rem[split..]) {
        return Err(ModelError.Invalid(PARTITION_MSG))
      }
      return Err(ModelError.Invalid(INVALID_MSG))
    }
  }
  Err(ModelError.Invalid(INVALID_MSG))
}

## True only with explicit evidence the media is removable or external.
export pure is_removable_or_external(info: DiskInfo) -> Bool {
  if info.internal == null {
    return false
  }
  if info.internal == false {
    return true
  }
  info.ejectable == true or info.removable == true or info.removable_media == true or info.removable_media_or_external == true
}

## Returns the readable-disk refusal message, or null when the disk is readable.
export pure validate_readable(info: DiskInfo, physical: List[Str]) -> Str? {
  if !info.whole_disk {
    return f"{info.identifier} is not a whole disk"
  }
  if !(info.identifier in physical) {
    return f"{info.identifier} is not a physical whole disk"
  }
  if info.total_size <= 0 or info.block_size <= 0 {
    return f"reported invalid geometry for {info.identifier}"
  }
  if info.total_size % info.block_size != 0 {
    return f"reported invalid geometry for {info.identifier}"
  }
  null
}

## Returns the erasable-disk refusal message, or null when the disk may be erased.
export pure validate_erasable(info: DiskInfo, physical: List[Str], root: List[Str]) -> Str? {
  let readable = validate_readable(info, physical)
  if readable != null {
    return readable
  }
  if !info.writable {
    return f"{info.identifier} is not writable"
  }
  if !is_removable_or_external(info) {
    return f"{info.identifier} is not removable/external; refusing it"
  }
  if info.identifier in root {
    return f"{info.identifier} backs the running system; refusing it"
  }
  null
}

## The qualify eligibility text shown by list and info.
export pure qualify_line(info: DiskInfo, physical: List[Str], root: List[Str]) -> Str {
  let refusal = validate_erasable(info, physical, root)
  if refusal == null {
    "eligible (erases the disk)"
  } else {
    refusal
  }
}

## Formats a byte count as decimal GB and binary GiB, matching Python.
export pure format_size(size: Int) -> Str {
  let gb = size.float() / 1000000000.0
  let gib = size.float() / 1073741824.0
  f"{gb.format(precision: 2)} GB ({gib.format(precision: 2)} GiB)"
}

## Formats the one-line disk summary used by the disk list.
export proc format_disk(info: DiskInfo) -> Result[Str, Error] {
  var detail = info.bus_protocol
  if detail == "" {
    detail = info.media_type
  }
  if detail == "" {
    detail = "(unknown)"
  }
  let speed = info.transport_speed_mbps
  if speed != null {
    let text = speed.format_number("g")?
    detail = f"{detail} {text} Mb/s"
  }
  let name = if info.media_name == "" { "(unknown)" } else { info.media_name }
  f"{info.device_node} — {name} — {format_size(info.total_size)} — {detail}"
}

pure tri_label(value: Bool?) -> Str {
  if value == null {
    "unknown"
  } else if value {
    "yes"
  } else {
    "no"
  }
}

pure pad_right(text: Str, width: Int) -> Str {
  var out = text
  var i = text.byte_len()
  while i < width {
    out += " "
    i += 1
  }
  out
}

## Formats the multi-line info block for one disk.
export proc info_lines(info: DiskInfo) -> Result[List[Str], Error] {
  var medium = "unknown"
  if info.solid_state == true {
    medium = "solid state"
  } else if info.solid_state == false {
    medium = "rotational"
  }
  var smart = info.smart_status
  if smart == "" or smart == "Not Supported" {
    smart = "unavailable (this says nothing about health)"
  }
  var media = info.media_name
  if media == "" {
    media = "(unknown)"
  }
  var protocol = info.bus_protocol
  if protocol == "" {
    protocol = "(unknown)"
  }
  var lines: List[Str] = [
    f"device:     {info.device_node}",
    f"raw device: {info.raw_node}",
    f"media:      {media}",
    f"medium:     {medium}",
    f"protocol:   {protocol}",
  ]
  let speed = info.transport_speed_mbps
  if speed != null {
    lines += [f"link speed: {speed.format_number("g")?} Mb/s"]
  }
  if info.transport_path != "" {
    lines += [f"bus path:   {info.transport_path}"]
  }
  if info.transport_version != "" {
    lines += [f"usb version: {info.transport_version}"]
  }
  if info.serial_number != "" {
    lines += [f"serial:     {info.serial_number}"]
  }
  if info.io_scheduler != "" {
    lines += [f"io sched:   {info.io_scheduler}"]
  }
  lines += [f"capacity:   {format_size(info.total_size)}"]
  lines += [f"block size: {info.block_size} bytes"]
  lines += [f"internal:   {tri_label(info.internal)}"]
  lines += [f"ejectable:  {tri_label(info.ejectable)}"]
  lines += [f"SMART:      {smart}"]
  if info.partitions.len() > 0 {
    lines += ["partitions:"]
    for partition in info.partitions {
      var detail = partition.filesystem
      if detail == "" {
        detail = "unknown fs"
      }
      var mounted = ""
      if partition.mountpoint != "" {
        mounted = f" mounted at {partition.mountpoint}"
      }
      lines += [f"  {pad_right(partition.identifier, 12)} {format_size(partition.size)}  {detail}{mounted}"]
    }
  }
  lines
}

## True when the name is exactly a whole-disk identifier, with no prefix.
export pure is_whole_name(name: Str) -> Bool {
  match normalize_disk(name) {
    Ok(id) => id == name,
    Err(_) => false,
  }
}

pure suffixes_consumed(rest: Str) -> Bool {
  var i = 0
  var ok = true
  while i < rest.byte_len() {
    let c = rest[i..i + 1]
    if c == "s" or c == "p" {
      let digits = leading_digits(rest[i + 1..])
      if digits == 0 {
        ok = false
        i = rest.byte_len()
      } else {
        i += 1 + digits
      }
    } else if c in "0123456789" {
      i += leading_digits(rest[i..])
    } else {
      ok = false
      i = rest.byte_len()
    }
  }
  ok and i == rest.byte_len()
}

## Maps any disk identifier to its whole-disk prefix, or null when the
## name is not a whole disk with partition-style suffixes.
export pure whole_disk_for_identifier(value: Str) -> Str? {
  var whole_end = -1
  if value.starts_with("disk") {
    let d = leading_digits(value[4..])
    if d > 0 {
      whole_end = 4 + d
    }
  } else if value.starts_with("nvme") {
    let rest = value[4..]
    let d1 = leading_digits(rest)
    if d1 > 0 and rest[d1..d1 + 1] == "n" {
      let d2 = leading_digits(rest[d1 + 1..])
      if d2 > 0 {
        whole_end = 4 + d1 + 1 + d2
      }
    }
  } else if value.starts_with("mmcblk") {
    let d = leading_digits(value[6..])
    if d > 0 {
      whole_end = 6 + d
    }
  } else {
    for prefix in ["xvd", "sd", "vd"] {
      if value.starts_with(prefix) {
        let rest = value[prefix.byte_len()..]
        var n = 0
        var done = false
        for i in range(rest.byte_len()) {
          let c = rest[i..i + 1]
          let is_letter = c in "abcdefghijklmnopqrstuvwxyz" or c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
          if !done and is_letter {
            n = i + 1
          } else {
            done = true
          }
        }
        if n > 0 {
          whole_end = prefix.byte_len() + n
        }
      }
    }
  }
  if whole_end < 0 {
    return null
  }
  if suffixes_consumed(value[whole_end..]) {
    value[..whole_end]
  } else {
    null
  }
}
