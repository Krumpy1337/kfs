# kfs

`kfs3` — 32 GiB+ cluster-based filesystem for kOS, written in pure K.

## Design

- 4 KiB clusters (8 x 512 B sectors) with a 32-bit cluster allocation table
- Dynamic FAT sizing from block device capacity (16 MiB up to 32 GiB+)
- O(1) lazy FAT sector initialization on format
- 256 directory entries with native Unix `chmod` permission bits
- Streaming file descriptors (`kfs3_open`, `kfs3_read`, `kfs3_write`, `kfs3_seek`, `kfs3_close`)

## Layout

- `src/kfs.k` — superblock, FAT cache, cluster chains, and FD I/O
- `src/vfs.k` — path resolution, directories, and VFS layer
