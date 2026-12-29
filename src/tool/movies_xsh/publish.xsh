##! Atomic publication helpers: source identity capture and guarded
##! replacement of a staged file over its unchanged source.

## Identity of a source file at capture time.
export type SourceIdentity = {dev: Int, ino: Int, mtime_ns: Int, size: Int}

## Captures the identity of the file at a path without following links.
export proc source_identity(path: Path) -> Result[SourceIdentity, Error] {
  match fs.stat(path, follow_symlinks: false) {
    Ok(st) => Ok(SourceIdentity(dev: st.dev, ino: st.ino, mtime_ns: st.mtime_ns, size: st.size)),
    Err(e) => Err(e),
  }
}

## Flushes a file's data to stable storage.
export proc fsync_file(path: Path) -> Result[Unit, Error] {
  fs.fsync(path)
}

## Replaces a source with a staged file only when the source still
## matches the identity captured before staging.
export proc atomic_replace(staged: Path, output: Path, expected: SourceIdentity?) -> Result[Unit, Str] {
  match fsync_file(staged) {
    Err(e) => Err(e.message),
    Ok(_) => {
      match expected {
        null => Err(f"source identity changed or was not captured: {output.display()}"),
        identity => {
          match source_identity(output) {
            Err(e) => Err(e.message),
            Ok(current) => {
              if current != identity {
                Err(f"source identity changed or was not captured: {output.display()}")
              } else {
                match staged.rename(to: output, overwrite: true) {
                  Ok(_) => Ok(()),
                  Err(e) => Err(e.message),
                }
              }
            }
          }
        }
      }
    }
  }
}
