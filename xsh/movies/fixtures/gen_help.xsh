##! Generate the packaged movies command's help from the frozen CLI fixtures.
cli main() {
  let fixtures = p"xsh/movies/fixtures/help"
  let text = (fixtures / "scan.txt").read_text()?
  let usage = text.split("\n\n")[0]
  var lines = [
    "##! Frozen CLI help and usage text. Regenerate from the repository root with",
    "##! xsh/run xsh/movies/fixtures/gen_help.xsh after any wording change.",
    "",
    "## Full scan help output.",
    f"export const HELP_SCAN: Str = {json.encode(text)?}",
    "",
    "## Usage block for scan errors.",
    f"export const USAGE_SCAN: Str = {json.encode(usage)?}",
    "",
  ]
  p"src/tool/movies_xsh/helptexts.xsh".write_atomic(lines.join("\n"))
}
