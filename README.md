# kfs

kfs3 cluster filesystem for kOS, written in K.

Uses 4 KiB clusters (8 sectors each) with a 32-bit allocation table sized from the underlying block device (tested from 16 MiB up to 32 GiB). Formatting is instant because FAT sectors are zeroed lazily as clusters get allocated.

Files:
- `src/kfs.k`: superblock, FAT cache, cluster chains, and streaming FD I/O (`kfs3_open/read/write/seek/close`)
- `src/vfs.k`: path resolution, directories, and 256-entry VFS table with Unix mode bits
