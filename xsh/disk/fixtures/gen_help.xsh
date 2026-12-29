##! Generate the packaged disk command's help from the frozen CLI fixtures.
cli main() {
  let fixtures = p"xsh/disk/fixtures/help"
  let disk = (fixtures / "disk.txt").read_text()?
  var lines = [
    "##! Frozen CLI help and usage text. Regenerate from the repository root with",
    "##! xsh/run xsh/disk/fixtures/gen_help.xsh after any wording change.",
    "",
    "## Full disk help output.",
    f"export const HELP_DISK: Str = {json.encode(disk)?}",
    "",
  ]
  for name in ["info", "scan", "bench", "qualify", "shred"] {
    let text = (fixtures / f"{name}.txt").read_text()?
    let usage = text.split("\n\n")[0]
    lines += [
      f"## Full {name} help output.",
      f"export const HELP_{name.upper()}: Str = {json.encode(text)?}",
      "",
      f"## Usage block for {name} errors.",
      f"export const USAGE_{name.upper()}: Str = {json.encode(usage)?}",
      "",
    ]
  }
  let disk_usage = disk.split("\n\n")[0]
  let top_text = (fixtures / "tool.txt").read_text()?
  let top = top_text.split("\n\n")[0]
  lines += [
    "## Full top-level help output.",
    f"export const HELP_TOP: Str = {json.encode(top_text)?}",
    "",
  ]
  lines += [
    "## Usage block for disk-level errors.",
    f"export const USAGE_DISK: Str = {json.encode(disk_usage)?}",
    "",
    "## Usage block for top-level unrecognized arguments.",
    f"export const USAGE_TOP: Str = {json.encode(top)?}",
    "",
  ]
  p"src/tool/disk_xsh/helptexts.xsh".write_atomic(lines.join("\n"))
}
