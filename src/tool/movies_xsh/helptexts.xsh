##! Frozen CLI help and usage text. Regenerate from the repository root with
##! xsh/run xsh/movies/fixtures/gen_help.xsh after any wording change.

## Full scan help output.
export const HELP_SCAN: Str = "usage: tool movies scan [-h] [paths ...]\n\npositional arguments:\n  paths       files or directories to scan\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool movies scan . Full reference: tool --help.\n"

## Usage block for scan errors.
export const USAGE_SCAN: Str = "usage: tool movies scan [-h] [paths ...]"

## Full merge-srt help output.
export const HELP_MERGE_SRT: Str = "usage: tool movies merge-srt [-h] directory\n\npositional arguments:\n  directory   directory containing .mp4 and .srt pairs\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool movies merge-srt movies Full reference: tool --help.\n"

## Usage block for merge-srt errors.
export const USAGE_MERGE_SRT: Str = "usage: tool movies merge-srt [-h] directory"

## Full mkvtomp4 help output.
export const HELP_MKVTOMP4: Str = "usage: tool movies mkvtomp4 [-h] [--apply] [--dest DEST] file [file ...]\n\npositional arguments:\n  file         MKV file(s) to remux\n\noptions:\n  -h, --help   show this help message and exit\n  --apply      actually remux (default is dry run)\n  --dest DEST  output directory (default: same as source)\n\nExamples: tool movies mkvtomp4 movie.mkv Full reference: tool --help.\n"

## Usage block for mkvtomp4 errors.
export const USAGE_MKVTOMP4: Str = "usage: tool movies mkvtomp4 [-h] [--apply] [--dest DEST] file [file ...]"

## Full loudnorm help output.
export const HELP_LOUDNORM: Str = "usage: tool movies loudnorm [-h] file [file ...]\n\npositional arguments:\n  file        files to normalize\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool movies loudnorm movie.mp4 Full reference: tool --help.\n"

## Usage block for loudnorm errors.
export const USAGE_LOUDNORM: Str = "usage: tool movies loudnorm [-h] file [file ...]"
