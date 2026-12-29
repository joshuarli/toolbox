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

## Flushes a directory's entries to stable storage.
export proc fsync_directory(path: Path) -> Result[Unit, Error] {
  fs.fsync(path)
}

## Whether any entry exists at a path, including a dangling link.
export proc lexists(path: Path) -> Bool {
  match fs.stat(path, follow_symlinks: false) {
    Ok(_) => true,
    Err(_) => false,
  }
}

## Renames a staged file onto a destination that must not exist.
export proc rename_exclusive(staged: Path, output: Path) -> Result[Unit, Str] {
  match staged.rename(to: output) {
    Ok(_) => Ok(()),
    Err(e) => Err(e.message),
  }
}

## Removes a published file only when it still matches the identity
## returned when it was published.
export proc remove_if_same_identity(output: Path, identity: SourceIdentity) -> Result[Unit, Str] {
  match fs.stat(output, follow_symlinks: false) {
    Err(_) => Ok(()),
    Ok(st) => {
      if st.dev == identity.dev and st.ino == identity.ino {
        match output.remove() {
          Ok(_) => Ok(()),
          Err(e) => Err(e.message),
        }
      } else {
        Ok(())
      }
    }
  }
}

## Publishes by copying through a private staging directory beside the
## output, for filesystems where hard links are unavailable.
export proc copy_exclusive(staged: Path, output: Path) -> Result[SourceIdentity, Str] {
  let sibling_result = fs.temp_sibling(output)
  let dir = match sibling_result {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    },
  }
  match dir.mkdir(parents: false) {
    Err(e) => Err(e.message),
    Ok(_) => {
      let local = dir / "payload"
      defer {
        let _ = local.remove()
        let _ = dir.remove_dir()
      }
      match staged.copy(to: local) {
        Err(e) => Err(e.message),
        Ok(_) => {
          match fsync_file(local) {
            Err(e) => Err(e.message),
            Ok(_) => {
              match source_identity(local) {
                Err(e) => Err(e.message),
                Ok(created) => {
                  match rename_exclusive(local, output) {
                    Ok(_) => Ok(created),
                    Err(message) => {
                      if lexists(output) {
                        Err(f"output already exists: {output.display()}")
                      } else {
                        Err(message)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

## Publishes one staged file without overwriting an existing output.
export proc publish_one(staged: Path, output: Path) -> Result[SourceIdentity, Str] {
  if lexists(output) {
    return Err(f"output already exists: {output.display()}")
  }
  let staged_result = source_identity(staged)
  let identity = match staged_result {
    Ok(value) => value,
    Err(e) => {
      return Err(e.message)
    },
  }
  match fs.link(staged, output) {
    Ok(_) => Ok(identity),
    Err(_) => {
      match copy_exclusive(staged, output) {
        Ok(created) => Ok(created),
        Err(message) => Err(message),
      }
    }
  }
}

## One staged file and its destination.
export type PublishPair = {staged: Path, output: Path}

## A published output path with the identity it was published under.
export type PublishedOutput = {output: Path, identity: SourceIdentity}

## Publishes every staged file, rolling back earlier outputs when one
## publication fails.
export proc publish_outputs(pairs: List[PublishPair]) -> Result[Unit, Str] {
  match publish_outputs_tracked(pairs) {
    Ok(_) => Ok(()),
    Err(message) => Err(message),
  }
}

## Publishes every staged file and returns the published outputs.
export proc publish_outputs_tracked(pairs: List[PublishPair]) -> Result[List[PublishedOutput], Str] {
  var published: List[PublishPair] = []
  var identities: List[SourceIdentity] = []
  for pair in pairs {
    match publish_one(pair.staged, pair.output) {
      Ok(identity) => {
        published += [pair]
        identities += [identity]
      }
      Err(message) => {
        var cleanup_errors: List[Str] = []
        var i = published.len() - 1
        while i >= 0 {
          match remove_if_same_identity(published[i].output, identities[i]) {
            Ok(_) => {}
            Err(detail) => {
              cleanup_errors += [detail]
            }
          }
          i -= 1
        }
        if cleanup_errors.is_empty() {
          return Err(message)
        }
        return Err(f"output publication failed: {message}; cleanup failed: {cleanup_errors.join(separator: "; ")}")
      }
    }
  }
  var out: List[PublishedOutput] = []
  var i = 0
  while i < published.len() {
    out += [PublishedOutput(output: published[i].output, identity: identities[i])]
    i += 1
  }
  Ok(out)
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
