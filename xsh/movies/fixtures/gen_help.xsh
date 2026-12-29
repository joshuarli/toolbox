##! Generate the packaged movies command's help from the frozen CLI fixtures.
cli main() {
  let fixtures = p"xsh/movies/fixtures/help"
  var lines = [
    "##! Frozen CLI help and usage text. Regenerate from the repository root with",
    "##! xsh/run xsh/movies/fixtures/gen_help.xsh after any wording change.",
    "",
  ]
  for name in ["scan", "merge-srt", "mkvtomp4", "loudnorm", "generate-library", "generate-library-generate", "generate-library-fetch", "prepare", "optimize", "convert", "inspect", "compare", "encode", "movies"] {
    let text = (fixtures / f"{name}.txt").read_text()?
    let usage = text.split("\n\n")[0]
    let const_name = name.split("-").join(separator: "_").upper()
    lines += [
      f"## Full {name} help output.",
      f"export const HELP_{const_name}: Str = {json.encode(text)?}",
      "",
      f"## Usage block for {name} errors.",
      f"export const USAGE_{const_name}: Str = {json.encode(usage)?}",
      "",
    ]
  }
  p"src/tool/movies_xsh/helptexts.xsh".write_atomic(lines.join("\n"))
}
