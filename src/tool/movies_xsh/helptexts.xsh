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

## Full generate-library help output.
export const HELP_GENERATE_LIBRARY: Str = "usage: tool movies generate-library [-h] {generate,fetch} ...\n\npositional arguments:\n  {generate,fetch}\n    generate        generate the HTML movie library page\n    fetch           fetch metadata for a specific movie\n\noptions:\n  -h, --help        show this help message and exit\n\nExamples: tool movies generate-library generate movies Full reference: tool\n--help.\n"

## Usage block for generate-library errors.
export const USAGE_GENERATE_LIBRARY: Str = "usage: tool movies generate-library [-h] {generate,fetch} ..."

## Full generate-library-generate help output.
export const HELP_GENERATE_LIBRARY_GENERATE: Str = "usage: tool movies generate-library generate [-h] dir\n\npositional arguments:\n  dir         movie library directory\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool movies generate-library generate movies Full reference: tool\n--help.\n"

## Usage block for generate-library-generate errors.
export const USAGE_GENERATE_LIBRARY_GENERATE: Str = "usage: tool movies generate-library generate [-h] dir"

## Full generate-library-fetch help output.
export const HELP_GENERATE_LIBRARY_FETCH: Str = "usage: tool movies generate-library fetch [-h] query\n\npositional arguments:\n  query       movie title to fetch\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool movies generate-library fetch Alien Full reference: tool\n--help.\n"

## Usage block for generate-library-fetch errors.
export const USAGE_GENERATE_LIBRARY_FETCH: Str = "usage: tool movies generate-library fetch [-h] query"

## Full prepare help output.
export const HELP_PREPARE: Str = "usage: tool movies prepare [-h] [--ffmpeg-only] paths [paths ...]\n\nWrite an Apple-ready MP4 beside each movie, merging matching .srt files and\nshrinking video where measured quality holds. Sources are kept. Ctrl-C\ndiscards the unfinished movie, keeps finished ones and exits 130; run the\ncommand again to continue.\n\npositional arguments:\n  paths          movie files or directories\n\noptions:\n  -h, --help     show this help message and exit\n  --ffmpeg-only  encode on the CPU with FFmpeg's x265 instead of VideoToolbox:\n                 far slower, but smaller for its quality and held to a higher\n                 fidelity gate\n\nExamples: tool movies prepare ~/Downloads/movies Full reference: tool --help.\n"

## Usage block for prepare errors.
export const USAGE_PREPARE: Str = "usage: tool movies prepare [-h] [--ffmpeg-only] paths [paths ...]"

## Full optimize help output.
export const HELP_OPTIMIZE: Str = "usage: tool movies optimize [-h] [--in-place] paths [paths ...]\n\npositional arguments:\n  paths       movie files or directories\n\noptions:\n  -h, --help  show this help message and exit\n  --in-place  replace verified MP4 inputs instead of writing siblings\n\nExamples: tool movies optimize ~/Movies Full reference: tool --help.\n"

## Usage block for optimize errors.
export const USAGE_OPTIMIZE: Str = "usage: tool movies optimize [-h] [--in-place] paths [paths ...]"

## Full convert help output.
export const HELP_CONVERT: Str = "usage: tool movies convert [-h] paths [paths ...]\n\npositional arguments:\n  paths       movie files or directories\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool movies convert movie.mkv Full reference: tool --help.\n"

## Usage block for convert errors.
export const USAGE_CONVERT: Str = "usage: tool movies convert [-h] paths [paths ...]"

## Full inspect help output.
export const HELP_INSPECT: Str = "usage: tool movies inspect [-h] path\n\npositional arguments:\n  path        movie file\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool movies inspect movie.mp4 Full reference: tool --help.\n"

## Usage block for inspect errors.
export const USAGE_INSPECT: Str = "usage: tool movies inspect [-h] path"

## Full compare help output.
export const HELP_COMPARE: Str = "usage: tool movies compare [-h] original candidate\n\npositional arguments:\n  original    reference movie\n  candidate   movie to score against the reference\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool movies compare original.mp4 optimized.mp4 Full reference: tool\n--help.\n"

## Usage block for compare errors.
export const USAGE_COMPARE: Str = "usage: tool movies compare [-h] original candidate"

## Full encode help output.
export const HELP_ENCODE: Str = "usage: tool movies encode [-h] [--hdr-policy {abort,retag,tonemap}]\n                          [--no-crop] [-y] [--delete] [--in-place]\n                          [--tmp-dir TMP_DIR] [--progress {auto,live,plain}]\n                          {hq,hq-720,sq-720,web,uhq,x265-hq} paths [paths ...]\n\npositional arguments:\n  {hq,hq-720,sq-720,web,uhq,x265-hq}\n                        encoding preset\n  paths                 files or directories to encode\n\noptions:\n  -h, --help            show this help message and exit\n  --hdr-policy {abort,retag,tonemap}\n                        how to handle HDR-tagged sources (default: abort)\n  --no-crop             disable automatic black-border detection and cropping\n                        (default: False)\n  -y, --yes             force encoding sources that would otherwise be skipped\n                        as already decent (default: False)\n  --delete              delete the source only after structural, fidelity and\n                        savings checks (default: False)\n  --in-place            replace the source MP4 only after structural, fidelity\n                        and savings checks (default: False)\n  --tmp-dir TMP_DIR     scratch directory for destructive encodes; defaults to\n                        staging beside the destination (default: None)\n  --progress {auto,live,plain}\n                        progress renderer; live forces ANSI in-place updates\n                        (default: auto)\n\nExamples: tool movies encode hq movie.mkv Full reference: tool --help.\n"

## Usage block for encode errors.
export const USAGE_ENCODE: Str = "usage: tool movies encode [-h] [--hdr-policy {abort,retag,tonemap}]\n                          [--no-crop] [-y] [--delete] [--in-place]\n                          [--tmp-dir TMP_DIR] [--progress {auto,live,plain}]\n                          {hq,hq-720,sq-720,web,uhq,x265-hq} paths [paths ...]"

## Full movies help output.
export const HELP_MOVIES: Str = "usage: tool movies [-h]\n                   {prepare,optimize,convert,inspect,compare,encode,generate-library} ...\n\nEncode, audit, and remux local video files. MOVIES_DATA_DIR overrides the\nmovie data directory.\n\npositional arguments:\n  {prepare,optimize,convert,inspect,compare,encode,generate-library}\n    prepare             make Apple-ready MP4s: merge matching .srt files and\n                        shrink video where measured quality holds\n    optimize            save space only after measuring output fidelity\n    convert             make a fidelity-measured hardware-validated Apple-\n                        native MP4; grows at most 3×\n    inspect             report tracks, color and Apple delivery compatibility\n    compare             measure sampled VMAF and size\n    encode              legacy preset encoder; use optimize or convert for\n                        verified output\n    generate-library    generate or fetch static movie-library metadata\n\noptions:\n  -h, --help            show this help message and exit\n\nExamples: tool movies scan . Full reference: tool --help.\n"

## Usage block for movies errors.
export const USAGE_MOVIES: Str = "usage: tool movies [-h]\n                   {prepare,optimize,convert,inspect,compare,encode,generate-library} ..."
