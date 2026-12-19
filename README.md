# kfs

`kfs3` cluster filesystem and hierarchical VFS for kOS, written in [K](https://github.com/Krumpy1337/k).

Uses 4 KiB clusters (8 sectors each) with a 32-bit allocation table dynamically sized from the underlying block device (VirtIO-SCSI, AHCI SATA, or ATA PIO, tested from 16 MiB up to 32 GiB). Formatting is instant because FAT sectors are zeroed lazily as clusters are allocated.

## Files

- `src/kfs.k`: superblock, FAT cache, cluster chains, and streaming FD I/O (`kfs3_open`, `read`, `write`, `seek`, `close`)
- `src/vfs.k`: hierarchical directory listing (`ls -a/-l`), `cd`/`..` navigation, and 256-entry VFS table with Unix mode bits
