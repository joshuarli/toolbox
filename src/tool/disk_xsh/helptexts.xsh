##! Frozen CLI help and usage text. Regenerate from the repository root with
##! xsh/run xsh/disk/fixtures/gen_help.xsh after any wording change.

## Full disk help output.
export const HELP_DISK: Str = "usage: tool disk [-h] {info,scan,bench,qualify,shred} ...\n\nList physical disks, or inspect, scan, benchmark, qualify or shred one.\n\npositional arguments:\n  {info,scan,bench,qualify,shred}\n    info                show identity, geometry, transport and SMART status\n    scan                read every byte without writing and report I/O errors\n    bench               run read-only performance workloads\n    qualify             ERASE a removable or external disk: benchmark, write\n                        and verify its full capacity\n    shred               scramble disk metadata by default (data remains\n                        recoverable)\n\noptions:\n  -h, --help            show this help message and exit\n\nExamples: tool disk Full reference: tool --help.\n"

## Full info help output.
export const HELP_INFO: Str = "usage: tool disk info [-h] [disk ...]\n\nShow identity, geometry, transport and SMART status without writing.\n\npositional arguments:\n  disk        whole disk identifier(s): disk4, sdb or /dev/sdb; repeat for\n              multiple disks (omit for interactive picker)\n\noptions:\n  -h, --help  show this help message and exit\n\nExamples: tool disk info disk4 Full reference: tool --help.\n"

## Usage block for info errors.
export const USAGE_INFO: Str = "usage: tool disk info [-h] [disk ...]"

## Full scan help output.
export const HELP_SCAN: Str = "usage: tool disk scan [-h] [--unmount] [--report REPORT] [disk ...]\n\nRead every byte without writing and report I/O errors. Ctrl-C stops after fio\nfinishes its current I/O, writes no report and exits 130; a second Ctrl-C\nexits without waiting.\n\npositional arguments:\n  disk             whole disk identifier(s): disk4, sdb or /dev/sdb; repeat\n                   for multiple disks (omit for interactive picker)\n\noptions:\n  -h, --help       show this help message and exit\n  --unmount        unmount the disk before running and leave it unmounted\n                   (cleanest results; qualify always unmounts)\n  --report REPORT  write a JSON report to this new file (default: no report)\n\nExamples: tool disk scan disk4 Full reference: tool --help.\n"

## Usage block for scan errors.
export const USAGE_SCAN: Str = "usage: tool disk scan [-h] [--unmount] [--report REPORT] [disk ...]"

## Full bench help output.
export const HELP_BENCH: Str = "usage: tool disk bench [-h] [--seconds SECONDS] [--unmount] [--report REPORT]\n                       [disk ...]\n\nRun read-only performance workloads. Ctrl-C stops after fio finishes its\ncurrent I/O, writes no report and exits 130; a second Ctrl-C exits without\nwaiting.\n\npositional arguments:\n  disk               whole disk identifier(s): disk4, sdb or /dev/sdb; repeat\n                     for multiple disks (omit for interactive picker)\n\noptions:\n  -h, --help         show this help message and exit\n  --seconds SECONDS  seconds per performance workload (default: 30)\n  --unmount          unmount the disk before running and leave it unmounted\n                     (cleanest results; qualify always unmounts)\n  --report REPORT    write a JSON report to this new file (default: no report)\n\nExamples: tool disk bench --seconds 10 disk4 Full reference: tool --help.\n"

## Usage block for bench errors.
export const USAGE_BENCH: Str = "usage: tool disk bench [-h] [--seconds SECONDS] [--unmount] [--report REPORT]\n                       [disk ...]"

## Full qualify help output.
export const HELP_QUALIFY: Str = "usage: tool disk qualify [-h] [--seconds SECONDS] [--report REPORT]\n                         [--verify-only] [--sampled]\n                         [disk ...]\n\nERASE a removable or external disk: benchmark, write and verify its full\ncapacity. Ctrl-C stops after fio finishes its current I/O, writes no report\nand exits 130; a second Ctrl-C exits without waiting. An interrupted run\nleaves the disk partly overwritten and unmounted.\n\npositional arguments:\n  disk               whole disk identifier(s): disk4, sdb or /dev/sdb; repeat\n                     for multiple disks (omit for interactive picker)\n\noptions:\n  -h, --help         show this help message and exit\n  --seconds SECONDS  seconds per performance workload (default: 30)\n  --report REPORT    write a JSON report to this new file (default: no report)\n  --verify-only      verify data written by a previous qualification without\n                     rewriting it\n  --sampled          write and verify sampled regions (~2% of capacity)\n                     instead of the full disk; much faster on large disks, not\n                     a full erase\n\nExamples: tool disk qualify --verify-only disk4 Full reference: tool --help.\n"

## Usage block for qualify errors.
export const USAGE_QUALIFY: Str = "usage: tool disk qualify [-h] [--seconds SECONDS] [--report REPORT]\n                         [--verify-only] [--sampled]\n                         [disk ...]"

## Full shred help output.
export const HELP_SHRED: Str = "usage: tool disk shred [-h] [--naive | --ata | --overwrite | --multi-pass |\n                       --crypto-erase | --recover]\n                       [disk ...]\n\nNaive mode destroys partition maps and scatters random writes. Data remains\nrecoverable. Use --overwrite for a slower host zero pass and complete read-\nback. An interrupted device erase may leave ATA Security enabled; --recover\nclears only toolbox's temporary password.\n\npositional arguments:\n  disk            whole disk identifier(s): disk4, sdb or /dev/sdb; repeat for\n                  multiple disks (omit for interactive picker)\n\noptions:\n  -h, --help      show this help message and exit\n  --naive         scramble disk and partition edges plus scattered regions\n                  (default)\n  --ata           request ATA Enhanced Security Erase on a supported drive\n  --overwrite     use one host zero pass and full read-back verification\n                  (slow; remapped flash cells are not covered)\n  --multi-pass    reserved for a future multi-pass erase mode; currently\n                  refuses without changing the disk\n  --crypto-erase  reserved for a future cryptographic erase mode; currently\n                  refuses without changing the disk\n  --recover       clear toolbox's temporary ATA password after an interrupted\n                  device erase\n\nExamples: tool disk shred sdg Full reference: tool --help.\n"

## Usage block for shred errors.
export const USAGE_SHRED: Str = "usage: tool disk shred [-h] [--naive | --ata | --overwrite | --multi-pass |\n                       --crypto-erase | --recover]\n                       [disk ...]"

## Usage block for disk-level errors.
export const USAGE_DISK: Str = "usage: tool disk [-h] {info,scan,bench,qualify,shred} ..."

## Usage block for top-level unrecognized arguments.
export const USAGE_TOP: Str = "usage: tool [-h] {disk,movies} ..."
