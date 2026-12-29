##! Frozen CLI help and usage text. Regenerate from the repository root with
##! xsh/run xsh/movies/fixtures/gen_help.xsh after any wording change.

## Full scan help output.
export const HELP_SCAN: Str = "usage: tool movies scan [-h] [paths ...]\n\npositional arguments:\n  paths       files or directories to scan\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool movies scan . Full reference: tool --help.\n"

## Usage block for scan errors.
export const USAGE_SCAN: Str = "usage: tool movies scan [-h] [paths ...]"
