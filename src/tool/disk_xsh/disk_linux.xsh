##! Linux backend: sysfs geometry, mounts and attachment identity.
##! Pure helpers mirror tool.disk.linux parsing; the sysfs reader takes
##! explicit roots so native tests run against fake trees, and SMART
##! reads go through the guarded linux ATA status call.

use diskio
use model
use safety

const SECTOR_BYTES = 512
const AUTOMOUNT_INHIBIT_DIR = "/run/tool-disk-automount-inhibit"

## One parsed /proc/mounts row.
export type Mount = {source: Str, mountpoint: Str, fstype: Str}

## Transport classification for one disk.
export type Transport = {protocol: Str, internal: Bool?}

## Negotiated USB link details for one disk.
export type UsbLink = {speed: Float?, path: Str, serial: Str, version: Str}

pure digits_of(s: Str) -> Int {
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
  s != "" and digits_of(s) == s.byte_len()
}

pure all_letters(s: Str) -> Bool {
  if s == "" {
    return false
  }
  var ok = true
  for i in range(s.byte_len()) {
    let c = s[i..i + 1]
    if !(c in "abcdefghijklmnopqrstuvwxyz" or c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ") {
      ok = false
    }
  }
  ok
}

## Maps a partition name to its whole disk, or null when not a partition.
export pure whole_disk_for_partition(name: Str) -> Str? {
  if name.starts_with("nvme") {
    let rest = name[4..]
    let d1 = digits_of(rest)
    if d1 > 0 and rest[d1..d1 + 1] == "n" {
      let rest2 = rest[d1 + 1..]
      let d2 = digits_of(rest2)
      if d2 > 0 and rest2[d2..d2 + 1] == "p" and all_digits(rest2[d2 + 1..]) {
        return name[..4 + d1 + 1 + d2]
      }
    }
    return null
  }
  if name.starts_with("mmcblk") {
    let rest = name[6..]
    let d = digits_of(rest)
    if d > 0 and rest[d..d + 1] == "p" and all_digits(rest[d + 1..]) {
      return name[..6 + d]
    }
    return null
  }
  for prefix in ["sd", "vd", "xvd"] {
    if name.starts_with(prefix) {
      let rest = name[prefix.byte_len()..]
      var letters = 0
      var done = false
      for i in range(rest.byte_len()) {
        let c = rest[i..i + 1]
        let is_letter = c in "abcdefghijklmnopqrstuvwxyz" or c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        if !done and is_letter {
          letters = i + 1
        } else {
          done = true
        }
      }
      if letters > 0 and all_digits(rest[letters..]) {
        return name[..prefix.byte_len() + letters]
      }
      return null
    }
  }
  null
}

pure unescape_mount(field: Str) -> Str {
  var out = ""
  var i = 0
  while i < field.byte_len() {
    let c = field[i..i + 1]
    if c == "\\" and i + 3 < field.byte_len() {
      let oct = field[i + 1..i + 4]
      let all_oct = (oct[0..1] in "01234567") and (oct[1..2] in "01234567") and (oct[2..3] in "01234567")
      if all_oct {
        let code = (oct[0..1].parse_int() ?? 0) * 64 + (oct[1..2].parse_int() ?? 0) * 8 + (oct[2..3].parse_int() ?? 0)
        out += bytes.from_ints([code]).decode_lossy()
        i += 4
      } else {
        out += c
        i += 1
      }
    } else {
      out += c
      i += 1
    }
  }
  out
}

## Parses /proc/mounts content into source and mountpoint rows.
export pure parse_mounts(text: Str) -> List[Mount] {
  var out: List[Mount] = []
  for line in text.lines() {
    let fields = line.split(" ")
    var cleaned: List[Str] = []
    for field in fields {
      if field != "" {
        cleaned += [field]
      }
    }
    if cleaned.len() >= 2 {
      out += [Mount(source: unescape_mount(cleaned[0]), mountpoint: unescape_mount(cleaned[1]), fstype: if cleaned.len() > 2 { cleaned[2] } else { "" })]
    }
  }
  out
}

pure mountpoint_for(source: Str, mounts: List[Mount]) -> Str? {
  for m in mounts {
    if m.source == source {
      return m.mountpoint
    }
  }
  null
}

pure is_mounted(identifier: Str, mounts: List[Mount]) -> Bool {
  let device = f"/dev/{identifier}"
  var found = false
  for m in mounts {
    if m.source == device {
      found = true
    }
    if m.source.starts_with("/dev/") and whole_disk_for_partition(m.source[5..]) == identifier {
      found = true
    }
  }
  found
}

## Resolves the whole disk backing / from mount table content.
export pure root_backing_from_mounts(text: Str) -> List[Str] {
  for m in parse_mounts(text) {
    if m.mountpoint == "/" {
      if !m.source.starts_with("/dev/") {
        return []
      }
      let name = m.source[5..]
      if model.is_whole_name(name) {
        return [name]
      }
      let whole = whole_disk_for_partition(name)
      if whole == null {
        return []
      }
      return [whole]
    }
  }
  []
}

## Parses diskseq, falling back to the dev major/minor pair.
export pure attachment_from_texts(diskseq: Str?, dev: Str?) -> Int? {
  if diskseq != null {
    match diskseq.parse_int() {
      Ok(n) => {
        return n
      }
      Err(_) => {}
    }
  }
  if dev != null {
    let parts = dev.split(":")
    if parts.len() == 2 {
      match parts[0].trim().parse_int() {
        Ok(major) => match parts[1].trim().parse_int() {
          Ok(minor) => {
            return major * 1000000 + minor
          }
          Err(_) => {}
        },
        Err(_) => {}
      }
    }
  }
  null
}

## Extracts the active scheduler name from queue/scheduler content.
export pure scheduler_from(text: Str) -> Str {
  for token in text.split(" ") {
    if token.starts_with("[") and token.ends_with("]") {
      return token[1..token.byte_len() - 1]
    }
  }
  text.trim()
}

## Classifies transport from the resolved sysfs device path.
export pure transport_from(identifier: Str, resolved: Str) -> Transport {
  if identifier.starts_with("nvme") {
    return Transport(protocol: "NVMe", internal: true)
  }
  if identifier.starts_with("mmcblk") {
    return Transport(protocol: "MMC", internal: true)
  }
  if "/usb" in resolved {
    return Transport(protocol: "USB", internal: false)
  }
  if "/ata" in resolved or "ahci" in resolved or "sata" in resolved {
    return Transport(protocol: "SATA", internal: true)
  }
  if identifier.starts_with("vd") or identifier.starts_with("xvd") {
    return Transport(protocol: "virtio", internal: true)
  }
  Transport(protocol: "", internal: null)
}

pure is_usb_segment(part: Str) -> Bool {
  let dash = part.split("-")
  if dash.len() != 2 {
    return false
  }
  if !all_digits(dash[0]) {
    return false
  }
  var ok = true
  for piece in dash[1].split(".") {
    if !all_digits(piece) {
      ok = false
    }
  }
  ok
}

pure last_of(text: Str, sep: Str) -> Str {
  var idx = -1
  for i in range(text.byte_len()) {
    if text[i..i + 1] == sep {
      idx = i
    }
  }
  if idx < 0 { text } else { text[idx + 1..] }
}

proc read_text_or(path: Path, fallback: Str) -> Str {
  match path.read_text() {
    Ok(text) => text,
    Err(_) => fallback,
  }
}

proc read_trimmed(path: Path) -> Str {
  read_text_or(path, "").trim()
}

proc read_int(path: Path) -> Int? {
  match path.read_text() {
    Err(_) => null,
    Ok(text) => match text.trim().parse_int() {
      Ok(n) => n,
      Err(_) => null,
    },
  }
}

proc is_file(path: Path) -> Bool {
  match fs.stat(path) {
    Ok(st) => st.kind == "file",
    Err(_) => false,
  }
}

## Lists partition names belonging to one whole disk under a sysfs root.
export proc partition_names(identifier: Str, block_root: Path) -> Result[List[Str], Error] {
  let directory = block_root / identifier
  match fs.children(directory) {
    Err(_) => Ok([]),
    Ok(entries) => {
      var names: List[Str] = []
      for entry in entries {
        let name = entry.name
        if name.starts_with(identifier) {
          let suffix = name[identifier.byte_len()..]
          let shaped = all_digits(suffix) or (suffix.starts_with("p") and all_digits(suffix[1..]))
          if shaped and is_file(directory / name / "partition")? {
            names += [name]
          }
        }
      }
      names |> sort()
    }
  }
}

proc usb_link(identifier: Str, block_root: Path, usb_devices: Path) -> UsbLink {
  let empty = UsbLink(speed: null, path: "", serial: "", version: "")
  let device_path = block_root / identifier / "device"
  let resolved_r = device_path.resolve()
  match resolved_r {
    Err(_) => empty,
    Ok(resolved) => {
      let parts = resolved.display().split("/")
      var bus_index = -1
      for i in range(parts.len()) {
        let part = parts[i]
        if part.starts_with("usb") and all_digits(part[3..]) {
          bus_index = i
        }
      }
      if bus_index < 0 {
        return empty
      }
      var segments: List[Str] = []
      var done = false
      for i in range(bus_index + 1, parts.len()) {
        let part = parts[i]
        if !done and is_usb_segment(part) {
          segments += [part]
        } else {
          done = true
        }
      }
      if segments.is_empty() {
        return UsbLink(speed: null, path: parts[bus_index], serial: "", version: "")
      }
      let device_segment = segments[segments.len() - 1]
      var speed: Float? = null
      let speed_text = read_text_or(usb_devices / device_segment / "speed", "")
      match speed_text.trim().parse_float() {
        Ok(v) => {
          speed = v
        }
        Err(_) => {}
      }
      let port_text = last_of(last_of(device_segment, "."), "-")
      let port_ok = all_digits(port_text)
      var labels: List[Str] = [parts[bus_index]]
      for segment in segments[..segments.len() - 1] {
        var label = segment
        let product = read_trimmed(usb_devices / segment / "product")
        let vendor = read_trimmed(usb_devices / segment / "idVendor")
        let product_id = read_trimmed(usb_devices / segment / "idProduct")
        if product != "" {
          label = f"{segment} {product}"
          if vendor != "" and product_id != "" {
            label = f"{label} ({vendor}:{product_id})"
          }
        }
        labels += [label]
      }
      if port_ok {
        labels += [f"port {port_text}"]
      } else {
        labels += [device_segment]
      }
      UsbLink(
        speed: speed,
        path: labels.join(separator: " / "),
        serial: read_trimmed(usb_devices / device_segment / "serial"),
        version: read_trimmed(usb_devices / device_segment / "version"),
      )
    }
  }
}

proc smart_status_str(identifier: Str) -> Str {
  let path = p"/dev/{identifier}"
  match diskio.open_raw(path, writable: false, direct: false) {
    Err(_) => "",
    Ok(h) => {
      var label = ""
      match h {
        diskio.Fd(fd) => {
          match linux.ata_smart_status(fd) {
            Ok(status) => {
              label = if status.passed { "Verified" } else { "Failing" }
            }
            Err(_) => {}
          }
        }
        diskio.File(_) => {}
      }
      let _ = diskio.close(h)
      label
    }
  }
}

## Builds the typed description of one disk from a sysfs tree.
export proc disk_info_from_sysfs(identifier: Str, block_root: Path, mounts_override: List[Mount]?, smart_override: Str?, usb_devices: Path = p"/sys/bus/usb/devices") -> Result[model.DiskInfo, Error] {
  if !model.is_whole_name(identifier) {
    return Err(safety.SafetyError.Refused(f"not a whole Linux disk identifier: {identifier}"))
  }
  let base = block_root / identifier
  let base_stat = fs.stat(base)
  match base_stat {
    Err(_) => {
      return Err(safety.SafetyError.Refused(f"{identifier} is not attached"))
    }
    Ok(st) => {
      if st.kind != "dir" {
        return Err(safety.SafetyError.Refused(f"{identifier} is not attached"))
      }
    }
  }
  let sectors = read_int(base / "size")
  let logical = read_int(base / "queue" / "logical_block_size")
  if sectors == null or logical == null {
    return Err(safety.SafetyError.Refused(f"could not determine the geometry of {identifier}"))
  }
  let sector_count: Int = sectors
  let logical_block: Int = logical
  if sector_count <= 0 or logical_block <= 0 {
    return Err(safety.SafetyError.Refused(f"could not determine the geometry of {identifier}"))
  }
  let removable = read_int(base / "removable")
  let read_only = read_int(base / "ro")
  var resolved_text = ""
  match (base / "device").resolve() {
    Ok(r) => {
      resolved_text = r.display()
    }
    Err(_) => {}
  }
  let transport = transport_from(identifier, resolved_text)
  let rotational = read_int(base / "queue" / "rotational")
  var solid_state: Bool? = null
  if transport.protocol != "USB" and rotational != null and (rotational == 0 or rotational == 1) {
    solid_state = rotational == 0
  }
  var removable_flag: Bool? = null
  if removable != null {
    removable_flag = removable == 1
  }
  let writable = read_only == 0
  var mounts: List[Mount] = []
  var mounts_from_file = false
  if mounts_override != null {
    mounts = mounts_override
  } else {
    let text = read_text_or(p"/proc/mounts", "")
    mounts = parse_mounts(text)
    mounts_from_file = true
  }
  let empty_link = UsbLink(speed: null, path: "", serial: "", version: "")
  var link = empty_link
  if transport.protocol == "USB" {
    link = usb_link(identifier, block_root, usb_devices)?
  }
  var serial_number = link.serial
  if serial_number == "" {
    serial_number = read_trimmed(base / "device" / "serial")
  }
  let vendor = read_trimmed(base / "device" / "vendor")
  let model_text = read_trimmed(base / "device" / "model")
  var media_name = ""
  if model_text != "" {
    media_name = f"{vendor} {model_text}".trim()
  } else {
    let name_text = read_trimmed(base / "device" / "name")
    media_name = if name_text != "" { name_text } else { vendor }
  }
  var partitions: List[model.PartitionInfo] = []
  for name in partition_names(identifier, block_root)? {
    let part_sectors = read_int(base / name / "size") ?? 0
    let mountpoint = mountpoint_for(f"/dev/{name}", mounts) ?? ""
    var filesystem = ""
    if mountpoint != "" and mounts_from_file {
      for m in mounts {
        if m.source == f"/dev/{name}" {
          filesystem = m.fstype
        }
      }
    }
    partitions += [model.PartitionInfo(
      identifier: name,
      size: part_sectors * SECTOR_BYTES,
      mountpoint: mountpoint,
      filesystem: filesystem,
    )]
  }
  var smart = ""
  if smart_override != null {
    smart = smart_override
  } else {
    smart = smart_status_str(identifier)?
  }
  var removable_external: Bool? = null
  if transport.internal != null {
    removable_external = !(transport.internal)
  }
  Ok(model.DiskInfo(
    identifier: identifier,
    device_node: f"/dev/{identifier}",
    raw_node: f"/dev/{identifier}",
    whole_disk: true,
    writable: writable,
    internal: transport.internal,
    ejectable: removable_flag,
    removable: removable_flag,
    removable_media: removable_flag,
    removable_media_or_external: removable_external,
    mounted: is_mounted(identifier, mounts),
    bus_protocol: transport.protocol,
    media_name: media_name,
    media_type: transport.protocol,
    total_size: sector_count * SECTOR_BYTES,
    block_size: logical_block,
    solid_state: solid_state,
    smart_status: smart,
    transport_speed_mbps: link.speed,
    transport_path: link.path,
    serial_number: serial_number,
    transport_version: link.version,
    io_scheduler: scheduler_from(read_text_or(base / "queue" / "scheduler", "")),
    partitions: partitions,
  ))
}

## Lists whole-disk names under a sysfs block root in sorted order.
export proc physical_names(block_root: Path) -> Result[List[Str], Error] {
  match fs.children(block_root) {
    Err(_) => Err(safety.SafetyError.Refused(f"could not list block devices under {block_root.display()}")),
    Ok(entries) => {
      var names: List[Str] = []
      for entry in entries {
        if model.is_whole_name(entry.name) {
          names += [entry.name]
        }
      }
      names |> sort()
    }
  }
}

## Reads the per-attachment identity of one disk from sysfs.
export proc registry_entry_id(identifier: Str, block_root: Path) -> Result[Int, Error] {
  if !model.is_whole_name(identifier) {
    return Err(safety.SafetyError.Refused(f"not a whole Linux disk identifier: {identifier}"))
  }
  let base = block_root / identifier
  var diskseq_text: Str? = null
  let seq_raw = read_text_or(base / "diskseq", "")
  if seq_raw.trim() != "" {
    diskseq_text = seq_raw.trim()
  }
  var dev_text: Str? = null
  let dev_raw = read_text_or(base / "dev", "")
  if dev_raw.trim() != "" {
    dev_text = dev_raw.trim()
  }
  let attachment = attachment_from_texts(diskseq_text, dev_text)
  if attachment != null {
    Ok(attachment)
  } else {
    Err(safety.SafetyError.Refused(f"could not determine the attachment identity of {identifier}"))
  }
}

## Returns partition byte ranges for one disk from sysfs start/size.
export proc partition_ranges(identifier: Str, block_root: Path) -> Result[List[safety.Range], Error] {
  var out: List[safety.Range] = []
  for name in partition_names(identifier, block_root)? {
    let base = block_root / identifier / name
    let start = read_int(base / "start")
    let size = read_int(base / "size")
    if start == null or size == null {
      return Err(safety.SafetyError.Refused(f"cannot determine partition geometry for {name}"))
    }
    out += [safety.Range(start: start * SECTOR_BYTES, size: size * SECTOR_BYTES)]
  }
  Ok(out)
}

## Lists mounted whole disk and partitions on Linux, fail-closed.
export proc mounted_volumes(identifier: Str, block_root: Path, mounts: List[Mount]) -> Result[List[Str], Error] {
  let names = physical_names(block_root)?
  if !(identifier in names) {
    return Err(safety.SafetyError.Refused(f"the backend did not list {identifier}; cannot prove what is mounted"))
  }
  var out: List[Str] = []
  if mountpoint_for(f"/dev/{identifier}", mounts) != null {
    out += [identifier]
  }
  for name in partition_names(identifier, block_root)? {
    if mountpoint_for(f"/dev/{name}", mounts) != null {
      out += [name]
    }
  }
  Ok(out)
}

## Returns the root prefix argv, or an empty list when already root.
export proc privilege_prefix() -> Result[List[Str], Error] {
  if applet.current_euid() == 0 {
    return Ok([])
  }
  let sudo = p"/usr/bin/sudo"
  let sudo_r = run.status $sudo -v
  if sudo_r.ok {
    return Ok([sudo.display(), "-n"])
  }
  let sudo_n = run.status $sudo -n true
  if sudo_n.ok {
    return Ok([sudo.display(), "-n"])
  }
  let doas = p"/usr/bin/doas"
  let doas_r = run.status $doas -n true
  if doas_r.ok {
    return Ok([doas.display()])
  }
  Err(safety.SafetyError.Refused("root privileges are required and could not be validated; run as root or configure sudo or passwordless doas"))
}

## Runs one command with root privileges and returns its exit status.
export proc run_privileged(argv: List[Str]) -> Result[Int, Error] {
  let prefix = privilege_prefix()?
  let full = prefix + argv
  let status = run.status @full
  match status.exit_code() {
    Ok(code) => Ok(code),
    Err(_) => Err(safety.SafetyError.Refused(f"could not execute {argv[0]}")),
  }
}

## Unmounts every filesystem whose source belongs to one device.
export proc unmount_disk(device_node: Str, block_root: Path) -> Result[Unit, Error] {
  let identifier = last_of(device_node, "/")
  let text = read_text_or(p"/proc/mounts", "")
  for m in parse_mounts(text) {
    let belongs = m.source == device_node or (m.source.starts_with("/dev/") and whole_disk_for_partition(m.source[5..]) == identifier)
    if belongs {
      let code = run_privileged(["umount", m.mountpoint])?
      if code != 0 {
        return Err(safety.SafetyError.Refused(f"could not unmount {m.mountpoint}"))
      }
    }
  }
  Ok()
}

## Creates the automount inhibit marker for one attachment.
export proc automount_inhibit(identifier: Str, attachment_id: Int, inhibit_dir: Path) -> Result[Path, Error] {
  let pid = process.current_pid()?
  let marker = inhibit_dir / f"{pid}"
  let mkdir_code = run_privileged(["mkdir", "-p", inhibit_dir.display()])?
  if mkdir_code != 0 {
    return Err(safety.SafetyError.Refused(f"could not inhibit automounting with {marker.display()}"))
  }
  let touch_code = run_privileged(["touch", marker.display()])?
  if touch_code != 0 {
    return Err(safety.SafetyError.Refused(f"could not inhibit automounting with {marker.display()}"))
  }
  let staged = fp"{env.get_or("TMPDIR", "/tmp")?}/tool-disk-marker-{pid}"
  staged.write(f"D:{attachment_id}\nN:{identifier}\n")?
  let copy_code = run_privileged(["cp", staged.display(), marker.display()])?
  let _ = staged.remove()
  if copy_code != 0 {
    return Err(safety.SafetyError.Refused(f"could not write automount inhibit marker {marker.display()}"))
  }
  Ok(marker)
}

## Removes one automount inhibit marker.
export proc automount_release(marker: Path) -> Result[Unit, Error] {
  let code = run_privileged(["rm", "-f", marker.display()])?
  if code != 0 {
    return Err(safety.SafetyError.Refused(f"could not remove automount inhibit marker {marker.display()}"))
  }
  Ok()
}
