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
