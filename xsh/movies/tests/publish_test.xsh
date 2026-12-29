use publish

test test_atomic_replace_requires_matching_identity { |ctx|
  let dir = test.temp_dir(ctx, name: "publish-replace")?
  let output = dir / "film.mp4"
  output.write(bytes.from_text("original"))?
  let staged = dir / "staged.mp4"
  staged.write(bytes.from_text("merged"))?
  let identity = publish.source_identity(output)?
  output.write(bytes.from_text("changed"))?
  match publish.atomic_replace(staged, output, identity) {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message.starts_with("source identity changed")
    },
  }
  assert output.read_text()? == "changed"
}

test test_atomic_replace_with_matching_identity { |ctx|
  let dir = test.temp_dir(ctx, name: "publish-ok")?
  let output = dir / "film.mp4"
  output.write(bytes.from_text("original"))?
  let staged = dir / "staged.mp4"
  staged.write(bytes.from_text("merged"))?
  let identity = publish.source_identity(output)?
  match publish.atomic_replace(staged, output, identity) {
    Ok(_) => {
      assert output.read_text()? == "merged"
    },
    Err(_) => {
      assert false
    },
  }
}

test test_copy_exclusive_preserves_existing_and_returns_created_identity { |ctx|
  let dir = test.temp_dir(ctx, name: "publish-copy")?
  let staged = dir / "stage"
  let output = dir / "output"
  staged.write(bytes.from_text("payload"))?
  match publish.copy_exclusive(staged, output) {
    Ok(identity) => {
      let created = publish.source_identity(output)?
      assert identity.dev == created.dev and identity.ino == created.ino
      assert output.read_text()? == "payload"
    },
    Err(_) => {
      assert false
    },
  }
  staged.write(bytes.from_text("replacement"))?
  match publish.copy_exclusive(staged, output) {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message.starts_with("output already exists:")
    },
  }
  assert output.read_text()? == "payload"
}

test test_copy_exclusive_missing_source_leaves_no_output { |ctx|
  let dir = test.temp_dir(ctx, name: "publish-copy-missing")?
  match publish.copy_exclusive(dir / "missing", dir / "output") {
    Ok(_) => {
      assert false
    },
    Err(_) => {}
  }
  assert !((dir / "output").is_file() ?? false)
}

test test_remove_only_matching_identity { |ctx|
  let dir = test.temp_dir(ctx, name: "publish-remove")?
  let output = dir / "output"
  output.write(bytes.from_text("first"))?
  let original = publish.source_identity(output)?
  let replacement = dir / "replacement"
  replacement.write(bytes.from_text("replacement"))?
  match replacement.rename(to: output, overwrite: true) {
    Ok(_) => {}
    Err(e) => {},
  }
  match publish.remove_if_same_identity(output, original) {
    Ok(_) => {}
    Err(_) => {
      assert false
    },
  }
  assert output.read_text()? == "replacement"
  let current = publish.source_identity(output)?
  match publish.remove_if_same_identity(output, current) {
    Ok(_) => {}
    Err(_) => {
      assert false
    },
  }
  assert !((output.is_file() ?? false))
  match publish.remove_if_same_identity(output, original) {
    Ok(_) => {}
    Err(_) => {
      assert false
    },
  }
}

test test_publish_returns_identities_and_rolls_back_on_collision { |ctx|
  let dir = test.temp_dir(ctx, name: "publish-outputs")?
  let first = dir / "stage1"
  let second = dir / "stage2"
  first.write(bytes.from_text("one"))?
  second.write(bytes.from_text("two"))?
  let out1 = dir / "out1"
  let out2 = dir / "out2"
  match publish.publish_outputs([
    publish.PublishPair(staged: first, output: out1),
    publish.PublishPair(staged: second, output: out2),
  ]) {
    Ok(_) => {}
    Err(_) => {
      assert false
    },
  }
  assert out1.read_text()? == "one"
  assert out2.read_text()? == "two"
  let _ = out1.remove()
  match publish.publish_outputs([
    publish.PublishPair(staged: first, output: out1),
    publish.PublishPair(staged: second, output: out2),
  ]) {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message.starts_with("output already exists:")
    },
  }
  assert !(out1.is_file() ?? false)
  assert out2.read_text()? == "two"
}

test test_publish_one_collision_preserves_existing { |ctx|
  let dir = test.temp_dir(ctx, name: "publish-collision")?
  let staged = dir / "stage"
  let output = dir / "output"
  staged.write(bytes.from_text("new"))?
  output.write(bytes.from_text("old"))?
  match publish.publish_one(staged, output) {
    Ok(_) => {
      assert false
    },
    Err(message) => {
      assert message.starts_with("output already exists:")
    },
  }
  assert output.read_text()? == "old"
}
