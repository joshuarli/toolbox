##! Disposable image inventory for the qualification command tests.
use model
use safety

## The worker sees a fixed capacity even when a test truncates the file.
export proc disk_info(kind: Str, identifier: Str) -> Result[model.DiskInfo, Error] {
  let dir = process.script_path()?.parent
  let image = dir / "media.img"
  let sector = (dir / "sector").read_text()?.parse_int() ?? 0
  Ok(model.DiskInfo(
    identifier: identifier, device_node: image.display(), raw_node: image.display(),
    whole_disk: true, writable: true, internal: false, ejectable: true,
    removable: true, removable_media: true, removable_media_or_external: true,
    mounted: false, bus_protocol: "USB", media_name: "fixture", media_type: "",
    total_size: 1048576 + 2 * sector, block_size: sector, solid_state: null,
    smart_status: "", transport_speed_mbps: null, transport_path: "",
    serial_number: "", transport_version: "", io_scheduler: "", partitions: [],
  ))
}

## One stable attachment.
export proc attachment_id(kind: Str, identifier: Str) -> Result[Int, Error] { Ok(1) }
## Only the staged image is selectable.
export proc physical_disks(kind: Str) -> Result[List[Str], Error] { Ok(["disk99"]) }
## No system volumes.
export proc root_backing_disks(kind: Str) -> Result[List[Str], Error] { Ok([]) }
## No mounts.
export proc mounted_volumes(kind: Str, identifier: Str) -> Result[List[Str], Error] { Ok([]) }
## Nothing to detach.
export proc unmount_disk(kind: Str, device_node: Str) -> Result[Unit, Error] { Ok() }
## No partitions.
export proc partition_ranges(kind: Str, identifier: Str) -> Result[List[safety.Range], Error] { Ok([]) }
## Images require no elevation.
export proc validate_privileges(kind: Str) -> Result[Unit, Error] { Ok() }
## Run the production worker as the test user.
export proc privilege_prefix(kind: Str) -> Result[List[Str], Error] { Ok([]) }
## No automounter.
export proc automount_inhibit(kind: Str, identifier: Str, attachment_id: Int) -> Result[Path?, Error] { Ok(null) }
## No marker.
export proc automount_inhibit_release(marker: Path) -> Result[Unit, Error] { Ok() }
## Only regular images.
export proc is_raw_device(kind: Str, path_text: Str) -> Result[Bool, Error] { Path(path_text).is_file() }
