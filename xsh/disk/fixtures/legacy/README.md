# Legacy fio verification fixtures

Generated independently with fio 3.42 (built from the fio-3.42 tag),
mirroring the legacy Python qualify jobs (`src/tool/disk/core.py`
pre-cutover): `--rw=write --verify=crc32c --verify_state_save=0
--do_verify=1 --ioengine=psync --iodepth=1`.

- `full.bin`: 4 MiB, `--bs=1m --size=4m --randseed=424242`
- `tail.bin`: 4096 bytes, `--bs=512 --size=4096 --randseed=777`
- `sampled.bin`: 4 MiB zero file with a 2 MiB write at offset 1 MiB,
  `--bs=1m --offset=1048576 --size=2097152 --randseed=999`

Each fixture also passes fio 3.42 `--verify_only=1` with the same
parameters (oracle check at generation time, 2026-12-29). The native
read-only decoder in `integrity.xsh` must verify all three without
modifying them.
