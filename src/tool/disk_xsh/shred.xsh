##! Shred planning and execution: naive edge/scatter writes, verified
##! zero overwrite, and ATA Enhanced Security Erase with recovery.
##! Every destructive stage revalidates attachment identity first.

use backend
use diskio
use model
use safety
use workloads

## Shred modes mirror the Python worker values.
export enum ShredMode: Str { Naive = "naive", Overwrite = "overwrite", Probe = "probe", Erase = "erase", Recover = "recover" }

## ATA pass-through and validation failures.
export error AtaError = Failed(message: Str)

## Prompt shown before a destructive shred.
export pure shred_prompt(identifier: Str) -> Str {
  f"Type exactly 'SHRED {identifier}' to continue: "
}

## Prompt shown before ATA password recovery.
export pure recover_prompt(identifier: Str) -> Str {
  f"Type exactly 'RECOVER ATA {identifier}' to continue: "
}

## True when the confirmation response matches exactly.
export pure confirmation_matches(expected: Str, response: Str) -> Bool {
  expected == response
}

const CHUNK_BYTES = 8 * 1024 * 1024
const REVALIDATE_BYTES = 1024 * 1024 * 1024
const MAX_SAMPLES = 8

pure plan_edges(size: Int, block: Int, start: Int, length: Int, width: Int, ranges: List[safety.Range]) -> Result[List[safety.Range], Error] {
  if start < 0 or length <= 0 or start + length > size or start % block != 0 or length % block != 0 {
    return Err(safety.SafetyError.Refused(f"invalid partition geometry at byte {start}"))
  }
  var span = width / block
  if span < 1 {
    span = 1
  }
  span *= block
  if span > length {
    span = length
  }
  Ok(ranges + [safety.Range(start: start, size: span), safety.Range(start: start + length - span, size: span)])
}

pure insertion_sort_ranges(ranges: List[safety.Range]) -> List[safety.Range] {
  var out: List[safety.Range] = []
  for range in ranges {
    var index = out.len()
    var placed = false
    var result: List[safety.Range] = []
    for existing in out {
      if !placed and range.start < existing.start {
        result += [range]
        placed = true
      }
      result += [existing]
    }
    if !placed {
      result += [range]
    }
    out = result
  }
  out
}

## Plans disjoint merged naive-shred ranges: disk edges, partition
## edges and up to 256 seeded scattered block spans.
export pure plan_naive_ranges(size: Int, block: Int, partitions: List[safety.Range], seed: Int) -> Result[List[safety.Range], Error] {
  if block <= 0 or size <= 0 or size % block != 0 {
    return Err(safety.SafetyError.Refused("invalid disk geometry"))
  }
  var ranges: List[safety.Range] = []
  match plan_edges(size, block, 0, size, CHUNK_BYTES, ranges) {
    Err(e) => {
      return Err(e)
    }
    Ok(next) => {
      ranges = next
    }
  }
  for partition in partitions {
    match plan_edges(size, block, partition.start, partition.size, 2 * 1024 * 1024, ranges) {
      Err(e) => {
        return Err(e)
      }
      Ok(next) => {
        ranges = next
      }
    }
  }
  let blocks = size / block
  var span = 256 * 1024 / block
  if span < 1 {
    span = 1
  }
  var regions = blocks / span
  if regions > 256 {
    regions = 256
  }
  var state = workloads.normalize_seed(seed)
  for index in range(regions) {
    let first = index * blocks / regions
    let limit = (index + 1) * blocks / regions
    let draws = limit - first - span + 1
    state = workloads.next_rand(state)
    let start = first + state % draws
    ranges += [safety.Range(start: start * block, size: span * block)]
  }
  let sorted = insertion_sort_ranges(ranges)
  var merged: List[safety.Range] = []
  for range in sorted {
    if merged.is_empty() {
      merged += [range]
    } else {
      let last = merged[merged.len() - 1]
      let last_end = last.start + last.size
      if range.start <= last_end {
        let end = range.start + range.size
        let keep = if end > last_end { end - last.start } else { last.size }
        merged = merged[..merged.len() - 1] + [safety.Range(start: last.start, size: keep)]
      } else {
        merged += [range]
      }
    }
  }
  Ok(merged)
}

## Disk identity decoded from an ATA IDENTIFY page.
export type AtaIdentity = {
  model: Str,
  serial: Str,
  security: Int,
  smart_supported: Bool,
  smart_enabled: Bool,
  enhanced_erase_minutes: Int?,
}

pure word_at(data: Bytes, word_index: Int) -> Int {
  let lo = data.byte_at(word_index * 2) ?? 0
  let hi = data.byte_at(word_index * 2 + 1) ?? 0
  lo + hi * 256
}

pure identify_text(data: Bytes, start_word: Int, end_word: Int) -> Str {
  var text = ""
  for w in range(start_word, end_word) {
    let word = word_at(data, w)
    text += bytes.from_ints([word / 256, word % 256]).decode_lossy()
  }
  text.trim()
}

pure printable(text: Str) -> Bool {
  var ok = true
  for i in range(text.byte_len()) {
    let b = text.byte_at(i) ?? 0
    if b < 32 or b > 126 {
      ok = false
    }
  }
  ok
}

## Parses a 512-byte ATA IDENTIFY page.
export pure parse_identify(data: Bytes) -> Result[AtaIdentity, Error] {
  if data.len() != 512 {
    return Err(AtaError.Failed(f"ATA IDENTIFY returned {data.len()} bytes instead of 512"))
  }
  let model_text = identify_text(data, 27, 47)
  let serial_text = identify_text(data, 10, 20)
  let first_word = word_at(data, 0)
  if first_word == 0 or first_word == 65535 or model_text == "" or !printable(model_text) or !printable(serial_text) {
    return Err(AtaError.Failed("ATA IDENTIFY returned invalid device data"))
  }
  let estimate = word_at(data, 90)
  var minutes: Int? = null
  if estimate != 0 and estimate != 65535 {
    minutes = estimate
  }
  Ok(AtaIdentity(
    model: model_text,
    serial: serial_text,
    security: word_at(data, 128),
    smart_supported: word_at(data, 82) % 2 == 1,
    smart_enabled: word_at(data, 85) % 2 == 1,
    enhanced_erase_minutes: minutes,
  ))
}

## ATA security feature bits from IDENTIFY word 128.
export pure security_supported(identity: AtaIdentity) -> Bool {
  identity.security % 2 == 1
}

## ATA security enabled bit.
export pure security_enabled(identity: AtaIdentity) -> Bool {
  identity.security / 2 % 2 == 1
}

## ATA security locked bit.
export pure security_locked(identity: AtaIdentity) -> Bool {
  identity.security / 4 % 2 == 1
}

## ATA security frozen bit.
export pure security_frozen(identity: AtaIdentity) -> Bool {
  identity.security / 8 % 2 == 1
}

## ATA enhanced erase support bit.
export pure enhanced_erase_supported(identity: AtaIdentity) -> Bool {
  identity.security / 32 % 2 == 1
}

## Refuses enhanced erase unless the drive cleanly supports it.
export pure validate_enhanced_erase(identity: AtaIdentity) -> Result[Unit, Error] {
  if !security_supported(identity) {
    return Err(AtaError.Failed("the drive does not report ATA Security support"))
  }
  if !enhanced_erase_supported(identity) {
    return Err(AtaError.Failed("the drive does not report ATA Enhanced Security Erase support"))
  }
  if security_enabled(identity) or security_locked(identity) {
    return Err(AtaError.Failed("ATA Security is already enabled or locked; use disk shred --recover only for a toolbox erase"))
  }
  if security_frozen(identity) {
    return Err(AtaError.Failed("ATA Security is frozen by the host and cannot be used until the drive is reconnected"))
  }
  Ok(())
}

const TOOL_PASSWORD = "ToolboxDiskErase"

## Builds the 512-byte security command data block.
export pure password_data(password: Str, enhanced: Bool) -> Result[Bytes, Error] {
  let raw = bytes.from_text(password)
  if raw.len() > 32 {
    return Err(AtaError.Failed("ATA security password exceeds 32 bytes"))
  }
  var values: List[Int] = []
  if enhanced {
    values += [2, 0]
  } else {
    values += [0, 0]
  }
  for i in range(32) {
    values += [raw.byte_at(i) ?? 0]
  }
  for _ in range(478) {
    values += [0]
  }
  bytes.from_ints(values)
}

pure set_at(values: List[Int], index: Int, value: Int) -> List[Int] {
  values[..index] + [value] + values[index + 1..]
}

## Builds a 16-byte ATA PASS-THROUGH (16) command block.
export pure ata_cdb(command: Int, protocol: Int, feature: Int, lba_mid: Int, lba_high: Int, transfer_in: Bool, has_transfer: Bool, ck_cond: Bool) -> Result[Bytes, Error] {
  var byte2 = 0
  if ck_cond {
    byte2 += 32
  }
  if has_transfer {
    byte2 += 6
    if transfer_in {
      byte2 += 8
    }
  }
  var cdb: List[Int] = []
  for _ in range(16) {
    cdb += [0]
  }
  cdb = set_at(cdb, 0, 133)
  cdb = set_at(cdb, 1, protocol * 2)
  cdb = set_at(cdb, 2, byte2)
  cdb = set_at(cdb, 4, feature)
  if has_transfer {
    cdb = set_at(cdb, 6, 1)
  }
  cdb = set_at(cdb, 10, lba_mid)
  cdb = set_at(cdb, 12, lba_high)
  cdb = set_at(cdb, 14, command)
  bytes.from_ints(cdb)
}

## Registers returned in an ATA status return descriptor.
export type AtaRegisters = {status: Int, error: Int, lba_mid: Int, lba_high: Int}

## Parses ATA registers from SCSI sense bytes, or null when absent.
export pure parse_registers(sense: Bytes) -> AtaRegisters? {
  if sense.len() < 8 {
    return null
  }
  let first = sense.byte_at(0) ?? 0
  if first != 114 and first != 115 {
    return null
  }
  let extra = sense.byte_at(7) ?? 0
  var end = 8 + extra
  if end > sense.len() {
    end = sense.len()
  }
  var offset = 8
  var found: AtaRegisters? = null
  while offset + 2 <= end and found == null {
    let length = sense.byte_at(offset + 1) ?? 0
    let descriptor_end = offset + 2 + length
    if descriptor_end > end {
      return null
    }
    if (sense.byte_at(offset) ?? 0) == 9 and length >= 12 {
      found = AtaRegisters(
        status: sense.byte_at(offset + 13) ?? 0,
        error: sense.byte_at(offset + 3) ?? 0,
        lba_mid: sense.byte_at(offset + 9) ?? 0,
        lba_high: sense.byte_at(offset + 11) ?? 0,
      )
    }
    offset = descriptor_end
  }
  found
}

## Chooses the erase command timeout from the drive estimate.
export pure erase_timeout_seconds(estimate_minutes: Int?) -> Int {
  var estimate = 240
  if estimate_minutes != null {
    estimate = estimate_minutes
  }
  var timeout = (estimate + 60) * 60
  if timeout < 1800 {
    timeout = 1800
  }
  if timeout > 43200 {
    timeout = 43200
  }
  timeout
}

## Outcome of one shred execution.
export type ShredResult = {
  failure: Str?,
  written: Int,
  error_count: Int,
  notes: List[Str],
}

pure failures_failure(count: Int) -> Str? {
  if count > 0 {
    f"{count} write, flush, or read-back errors; do not trust this disk."
  } else {
    null
  }
}

## Reads the same attachment again and binds it to the selection.
export proc fresh_same_disk(kind: Str, expected: safety.Target) -> Result[model.DiskInfo, Error] {
  let current = backend.disk_info(kind, expected.info.identifier)?
  let attachment = backend.attachment_id(kind, expected.info.identifier)?
  let refusal = safety.check_same_disk(expected, current, attachment)
  if refusal != null {
    return Err(safety.SafetyError.Refused(refusal))
  }
  Ok(current)
}

## Reproves readability, erasability or unmounted state on a fresh read.
export proc revalidate_target(kind: Str, expected: safety.Target, level: Str) -> Result[model.DiskInfo, Error] {
  let current = fresh_same_disk(kind, expected)?
  let physical = backend.physical_disks(kind)?
  let readable = model.validate_readable(current, physical)
  if readable != null {
    return Err(safety.SafetyError.Refused(readable))
  }
  if level == "readable" {
    return Ok(current)
  }
  let root = backend.root_backing_disks(kind)?
  let erasable = model.validate_erasable(current, physical, root)
  if erasable != null {
    return Err(safety.SafetyError.Refused(erasable))
  }
  if level == "readable-unmounted" {
    let mounted = backend.mounted_volumes(kind, current.identifier)?
    let unmounted = safety.check_unmounted(current, mounted)
    if unmounted != null {
      return Err(safety.SafetyError.Refused(unmounted))
    }
    return Ok(current)
  }
  if level == "unmounted" {
    let mounted = backend.mounted_volumes(kind, current.identifier)?
    let unmounted = safety.check_unmounted(current, mounted)
    if unmounted != null {
      return Err(safety.SafetyError.Refused(unmounted))
    }
  }
  Ok(current)
}

## Executes naive edge and scattered random writes with periodic
## identity revalidation, then flushes. Failures stop the run.
export proc execute_naive(h: diskio.DiskHandle, kind: Str, target: safety.Target, ranges: List[safety.Range], path: Path, revalidate: Bool) -> Result[ShredResult, Error] {
  let block = target.info.block_size
  var chunk = CHUNK_BYTES / block
  if chunk < 1 {
    chunk = 1
  }
  chunk *= block
  var written = 0
  var next_check = REVALIDATE_BYTES
  var notes: List[Str] = []
  for range in ranges {
    var offset = range.start
    let end = range.start + range.size
    while offset < end {
      if revalidate and written >= next_check {
        match revalidate_target(kind, target, "erasable") {
          Err(e) => {
            return Ok(ShredResult(failure: e.message, written: written, error_count: 1, notes: notes))
          }
          Ok(_) => {}
        }
        next_check = written + REVALIDATE_BYTES
      }
      var length = chunk
      if offset + length > end {
        length = end - offset
      }
      let data = random.secure_bytes(length)?
      match diskio.write_at(h, offset, data, alignment: block) {
        Err(e) => {
          return Ok(ShredResult(failure: f"write starting at byte {offset} ({length} bytes) failed: {e.message}", written: written, error_count: 1, notes: notes))
        }
        Ok(_) => {}
      }
      written += length
      offset += length
    }
  }
  match diskio.flush(h, path) {
    diskio.Failed(_) => {
      return Ok(ShredResult(failure: "could not confirm the changes were saved. Warning: device cache flush failed.", written: written, error_count: 1, notes: notes))
    }
    diskio.Unsupported(_) => {
      return Ok(ShredResult(failure: "could not confirm the changes were saved. Warning: device cache flush unsupported by this device.", written: written, error_count: 1, notes: notes))
    }
    diskio.Confirmed => {}
  }
  if revalidate {
    match revalidate_target(kind, target, "erasable") {
      Err(e) => {
        return Ok(ShredResult(failure: e.message, written: written, error_count: 1, notes: notes))
      }
      Ok(_) => {}
    }
  }
  match backend.flush_device_cache(kind, path) {
    Ok(false) => {
      return Ok(ShredResult(failure: "could not confirm the changes were saved. Warning: device cache flush unsupported by this device.", written: written, error_count: 1, notes: notes))
    }
    Ok(true) => {}
    Err(e) => {
      return Ok(ShredResult(failure: f"could not confirm the changes were saved. Warning: device cache flush failed ({e.message}).", written: written, error_count: 1, notes: notes))
    }
  }
  Ok(ShredResult(failure: null, written: written, error_count: 0, notes: notes))
}

## Executes one full zero pass and read-back verification.
export proc execute_overwrite(h: diskio.DiskHandle, kind: Str, target: safety.Target, path: Path, revalidate: Bool) -> Result[ShredResult, Error] {
  let total = target.info.total_size
  let block = target.info.block_size
  var chunk_size = CHUNK_BYTES - CHUNK_BYTES % block
  if chunk_size < block {
    chunk_size = block
  }
  let zeros = bytes.zero(chunk_size)?
  var errors = 0
  var notes: List[Str] = []
  var samples: List[Str] = []
  var next_revalidation = REVALIDATE_BYTES
  var offset = 0
  while offset < total {
    if revalidate and offset >= next_revalidation {
      match revalidate_target(kind, target, "erasable") {
        Err(e) => {
          return Ok(ShredResult(failure: e.message, written: offset, error_count: errors + 1, notes: notes))
        }
        Ok(_) => {}
      }
      next_revalidation = offset + REVALIDATE_BYTES
    }
    var length = chunk_size
    if offset + length > total {
      length = total - offset
    }
    match diskio.write_at(h, offset, zeros[..length], alignment: block) {
      Err(e) => {
        let fatal = "Bad file descriptor" in e.message or "No such device" in e.message or "Device not configured" in e.message
        if fatal {
          return Ok(ShredResult(failure: e.message, written: offset, error_count: errors + 1, notes: notes))
        }
        errors += 1
        if samples.len() < MAX_SAMPLES {
          samples += [f"ERROR: zero pass at byte {offset}: {e.message}"]
        }
      }
      Ok(_) => {}
    }
    offset += length
  }
  match diskio.flush(h, path) {
    diskio.Failed(message) => {
      errors += 1
      if samples.len() < MAX_SAMPLES {
        samples += [f"ERROR: zero pass at byte 0: fsync: {message}"]
      }
    }
    diskio.Unsupported(message) => {
      errors += 1
      if samples.len() < MAX_SAMPLES {
        samples += [f"ERROR: zero pass at byte 0: fsync unsupported: {message}"]
      }
    }
    diskio.Confirmed => {}
  }
  match backend.flush_device_cache(kind, path) {
    Ok(false) => {
      errors += 1
      if samples.len() < MAX_SAMPLES {
        samples += ["ERROR: zero pass at byte 0: device cache flush unsupported by this device"]
      }
    }
    Ok(true) => {}
    Err(e) => {
      errors += 1
      if samples.len() < MAX_SAMPLES {
        samples += [f"ERROR: zero pass at byte 0: cache flush: {e.message}"]
      }
    }
  }
  var verify_offset = 0
  next_revalidation = REVALIDATE_BYTES
  while verify_offset < total {
    if revalidate and verify_offset >= next_revalidation {
      match revalidate_target(kind, target, "erasable") {
        Err(e) => {
          return Ok(ShredResult(failure: e.message, written: total, error_count: errors + 1, notes: notes + samples))
        }
        Ok(_) => {}
      }
      next_revalidation = verify_offset + REVALIDATE_BYTES
    }
    var length = chunk_size
    if verify_offset + length > total {
      length = total - verify_offset
    }
    match diskio.read_at(h, verify_offset, length, alignment: block) {
      Err(e) => {
        errors += 1
        if samples.len() < MAX_SAMPLES {
          samples += [f"ERROR: zero verification at byte {verify_offset}: {e.message}"]
        }
      }
      Ok(data) => {
        if data.len() != length {
          errors += 1
          if samples.len() < MAX_SAMPLES {
            samples += [f"ERROR: zero verification at byte {verify_offset}: short read ({data.len()} of {length} bytes)"]
          }
        } else if hash.crc32c(data) != hash.crc32c(zeros[..length]) {
          var first_nonzero = verify_offset
          var found = false
          for i in range(data.len()) {
            if !found and (data.byte_at(i) ?? 0) != 0 {
              first_nonzero = verify_offset + i
              found = true
            }
          }
          errors += 1
          if samples.len() < MAX_SAMPLES {
            samples += [f"ERROR: zero verification at byte {first_nonzero}: read-back contains nonzero data"]
          }
        }
      }
    }
    verify_offset += length
  }
  Ok(ShredResult(failure: failures_failure(errors), written: total, error_count: errors, notes: notes + samples))
}

## Outcome of one ATA issue: transferred data plus device registers.
export type AtaOutcome = {data: Bytes, registers: AtaRegisters?}

proc interpret_ata(status: Int, host_status: Int, driver_status: Int, sense: Bytes, allow_error: Bool) -> Result[AtaRegisters?, Error] {
  if host_status != 0 or (driver_status != 0 and driver_status != 8) {
    return Err(AtaError.Failed(f"ATA pass-through transport failed (host={host_status}, driver={driver_status})"))
  }
  let registers = parse_registers(sense)
  if status != 0 and status != 2 {
    return Err(AtaError.Failed(f"ATA pass-through returned SCSI status {status}"))
  }
  if status == 2 and registers == null {
    return Err(AtaError.Failed("ATA pass-through returned CHECK CONDITION without ATA status"))
  }
  if registers != null and registers.status % 2 == 1 and !allow_error {
    return Err(AtaError.Failed(f"ATA command failed (error register {registers.error})"))
  }
  Ok(registers)
}

proc issue_ata_in(fd: Int, cdb: Bytes, length: Int, timeout_ms: Int, allow_error: Bool) -> Result[AtaOutcome, Error] {
  match linux.sg_io_command(fd, cdb, length, timeout_ms: timeout_ms) {
    Ok(outcome) => {
      let registers = interpret_ata(outcome.status, outcome.host_status, outcome.driver_status, outcome.sense, allow_error)?
      Ok(AtaOutcome(data: outcome.data, registers: registers))
    }
    Err(e) => Err(AtaError.Failed(f"ATA pass-through failed: {e.message}")),
  }
}

proc issue_ata_out(fd: Int, cdb: Bytes, payload: Bytes, timeout_ms: Int, allow_error: Bool) -> Result[AtaOutcome, Error] {
  match linux.sg_io_command(fd, cdb, payload, timeout_ms: timeout_ms) {
    Ok(outcome) => {
      let registers = interpret_ata(outcome.status, outcome.host_status, outcome.driver_status, outcome.sense, allow_error)?
      Ok(AtaOutcome(data: outcome.data, registers: registers))
    }
    Err(e) => Err(AtaError.Failed(f"ATA pass-through failed: {e.message}")),
  }
}

proc security_command(fd: Int, command: Int, password: Str, enhanced: Bool, timeout_ms: Int) -> Result[Unit, Error] {
  let cdb = ata_cdb(command, 5, 0, 0, 0, false, true, false)?
  let payload = password_data(password, enhanced: enhanced)?
  match issue_ata_out(fd, cdb, payload, timeout_ms, false) {
    Ok(_) => Ok(()),
    Err(e) => Err(AtaError.Failed(f"ATA Security command {command} failed: {e.message}")),
  }
}

proc identify_live(fd: Int) -> Result[AtaIdentity, Error] {
  let cdb = ata_cdb(236, 4, 0, 0, 0, true, true, false)?
  var attempt = 0
  var result: Result[AtaIdentity, Error] = Err(AtaError.Failed("ATA IDENTIFY returned invalid device data"))
  while attempt < 2 {
    match issue_ata_in(fd, cdb, 512, 15000, false) {
      Err(e) => {
        return Err(e)
      }
      Ok(outcome) => {
        match parse_identify(outcome.data) {
          Ok(identity) => {
            return Ok(identity)
          }
          Err(e) => {
            result = Err(e)
          }
        }
      }
    }
    attempt += 1
  }
  result
}

## Outcome of an erase or recovery sequence with its report lines.
export type AtaRun = {lines: List[Str], failure: Str?}

proc fd_of(h: diskio.DiskHandle) -> Result[Int, Error] {
  match h {
    diskio.Fd(fd) => Ok(fd),
    diskio.File(_) => Err(AtaError.Failed("ATA commands require a raw descriptor")),
  }
}

## Probes enhanced erase support; lines mirror the Python report.
export proc probe_erase(h: diskio.DiskHandle) -> Result[AtaRun, Error] {
  let fd = fd_of(h)?
  match identify_live(fd) {
    Err(e) => Ok(AtaRun(lines: [], failure: f"fast device erase is unavailable: {e.message}")),
    Ok(identity) => {
      match validate_enhanced_erase(identity) {
        Err(e) => Ok(AtaRun(lines: [], failure: f"fast device erase is unavailable: {e.message}")),
        Ok(_) => {
          var lines: List[Str] = [f"ATA Enhanced Security Erase supported by {identity.model}."]
          let minutes = identity.enhanced_erase_minutes
          if minutes != null {
            lines += [f"Drive-reported estimate: {minutes} minutes."]
          } else {
            lines += ["Drive-reported estimate: unavailable."]
          }
          Ok(AtaRun(lines: lines, failure: null))
        }
      }
    }
  }
}

## Runs ATA Enhanced Security Erase with password compensation.
export proc run_enhanced_erase(h: diskio.DiskHandle) -> Result[AtaRun, Error] {
  let fd = fd_of(h)?
  var lines: List[Str] = []
  let identity = identify_live(fd)?
  match validate_enhanced_erase(identity) {
    Err(e) => {
      return Ok(AtaRun(lines: lines, failure: e.message))
    }
    Ok(_) => {}
  }
  lines += [f"ATA Enhanced Security Erase supported by {identity.model}."]
  let estimate = identity.enhanced_erase_minutes
  if estimate != null {
    lines += [f"Drive-reported estimate: {estimate} minutes."]
  } else {
    lines += ["Drive-reported estimate: unavailable."]
  }
  let timeout_ms = erase_timeout_seconds(identity.enhanced_erase_minutes) * 1000
  var erase_sent = false
  var failure: Str? = null
  match security_command(fd, 241, TOOL_PASSWORD, false, 15000) {
    Err(e) => {
      failure = e.message
    }
    Ok(_) => {
      lines += ["Starting ATA Enhanced Security Erase; the drive does not provide live progress."]
      let prepare_cdb = ata_cdb(243, 3, 0, 0, 0, false, false, false)?
      match issue_ata_in(fd, prepare_cdb, 0, 15000, false) {
        Err(e) => {
          failure = e.message
        }
        Ok(_) => {
          erase_sent = true
          match security_command(fd, 244, TOOL_PASSWORD, true, timeout_ms) {
            Err(e) => {
              failure = e.message
            }
            Ok(_) => {
              match identify_live(fd) {
                Err(e) => {
                  failure = e.message
                }
                Ok(erased) => {
                  if security_enabled(erased) or security_locked(erased) {
                    failure = "the drive reports ATA Security still enabled after erase; use disk shred --recover"
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  if failure != null {
    if !erase_sent {
      lines += ["The drive erase command was not sent."]
      match security_command(fd, 246, TOOL_PASSWORD, false, 15000) {
        Ok(_) => {}
        Err(_) => {
          lines += ["The temporary ATA password could not be cleared; use disk shred --recover after reconnecting."]
        }
      }
    } else {
      lines += ["The erase result is uncertain; use disk shred --recover after reconnecting if the drive is locked."]
    }
    return Ok(AtaRun(lines: lines, failure: failure))
  }
  Ok(AtaRun(lines: lines, failure: null))
}

## Clears toolbox's temporary ATA password after an interrupted erase.
export proc run_recovery(h: diskio.DiskHandle) -> Result[AtaRun, Error] {
  let fd = fd_of(h)?
  var lines: List[Str] = []
  let identity = identify_live(fd)?
  if !security_enabled(identity) {
    lines += ["The drive has no active ATA Security password."]
    return Ok(AtaRun(lines: lines, failure: null))
  }
  if security_frozen(identity) {
    return Ok(AtaRun(lines: lines, failure: "ATA Security is frozen by the host; reconnect the drive before recovery"))
  }
  if security_locked(identity) {
    match security_command(fd, 242, TOOL_PASSWORD, false, 15000) {
      Err(e) => {
        return Ok(AtaRun(lines: lines, failure: e.message))
      }
      Ok(_) => {}
    }
  }
  match security_command(fd, 246, TOOL_PASSWORD, false, 15000) {
    Err(e) => {
      return Ok(AtaRun(lines: lines, failure: e.message))
    }
    Ok(_) => {}
  }
  match identify_live(fd) {
    Err(e) => {
      return Ok(AtaRun(lines: lines, failure: e.message))
    }
    Ok(recovered) => {
      if security_enabled(recovered) or security_locked(recovered) {
        return Ok(AtaRun(lines: lines, failure: "the drive still reports ATA Security enabled after recovery"))
      }
    }
  }
  lines += ["Toolbox's temporary ATA password was cleared; this does not prove an interrupted erase completed."]
  Ok(AtaRun(lines: lines, failure: null))
}
