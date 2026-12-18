const KFS3_MAGIC = 0x3353464B;
const KFS_SUPER_LBA = 1024;
const KFS3_DIR_LBA = 1032;
const KFS3_DIR_SECS = 32;
const KFS3_FAT_LBA = 1072;
const KFS3_CL_SECS = 8;
const KFS3_CL_BYTES = 4096;
const KFS3_EOF = 0x0FFFFFFF;

static u8 kfs_sec[512];
static u8 kfs3_fat_buf[512];
static int kfs3_fat_cached;
static int kfs_mounted;
static int kfs3_total_cl;
static int kfs3_fat_secs;
static int kfs3_data_lba;
static int kfs3_next_free;
static int kfs3_used_cl;
static int kfs3_fat_zeroed;
static int kfs3_slot_cl[256];
static int kfs3_fd_used[16];
static int kfs3_fd_slot[16];
static int kfs3_fd_pos[16];

void kfs_zero_buf(u8* buf) {
    let i = 0;
    let steps = 0;
    while (steps < limit_vmm_entries()) {
        steps = steps + 1;
        if (i >= 512) { return; }
        buf[i] = (u8)0;
        i = i + 1;
    }
    k_warn_limit("kfs_zero_buf");
}

void kfs_zero_sec() { kfs_zero_buf(kfs_sec); }

void kfs_put_u32_buf(u8* buf, int off, int v) {
    buf[off] = (u8)(v & 0xFF);
    buf[off + 1] = (u8)((v >> 8) & 0xFF);
    buf[off + 2] = (u8)((v >> 16) & 0xFF);
    buf[off + 3] = (u8)((v >> 24) & 0xFF);
}

int kfs_get_u32_buf(u8* buf, int off) {
    let b0 = (int)buf[off];
    let b1 = (int)buf[off + 1];
    let b2 = (int)buf[off + 2];
    let b3 = (int)buf[off + 3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

void kfs_put_u32(int off, int v) { kfs_put_u32_buf(kfs_sec, off, v); }
int kfs_get_u32(int off) { return kfs_get_u32_buf(kfs_sec, off); }

void kfs3_write_super() {
    if (kfs_mounted == 0) { return; }
    kfs_zero_sec();
    kfs_put_u32(0, KFS3_MAGIC);
    kfs_put_u32(4, 3);
    kfs_put_u32(8, KFS3_CL_SECS);
    kfs_put_u32(12, kfs3_total_cl);
    kfs_put_u32(16, KFS3_DIR_LBA);
    kfs_put_u32(20, KFS3_DIR_SECS);
    kfs_put_u32(24, KFS3_FAT_LBA);
    kfs_put_u32(28, kfs3_fat_secs);
    kfs_put_u32(32, kfs3_data_lba);
    kfs_put_u32(36, kfs3_next_free);
    kfs_put_u32(40, kfs3_used_cl);
    kfs_put_u32(44, kfs3_fat_zeroed);
    if (!blk_write_sector(KFS_SUPER_LBA, kfs_sec)) { return; }
}

void kfs3_fat_load(int fsec) {
    if (kfs3_fat_cached == fsec) { return; }
    if (fsec >= kfs3_fat_zeroed) {
        kfs_zero_buf(kfs3_fat_buf);
        if (!blk_write_sector(KFS3_FAT_LBA + fsec, kfs3_fat_buf)) { return; }
        kfs3_fat_zeroed = fsec + 1;
        kfs3_fat_cached = fsec;
        return;
    }
    if (!blk_read_sector(KFS3_FAT_LBA + fsec, kfs3_fat_buf)) { kfs_zero_buf(kfs3_fat_buf); return; }
    kfs3_fat_cached = fsec;
}

int kfs3_fat_get(int cl) {
    if (cl < 2 || cl >= kfs3_total_cl + 2) { return KFS3_EOF; }
    let fsec = cl / 128;
    let off = (cl & 127) * 4;
    kfs3_fat_load(fsec);
    return kfs_get_u32_buf(kfs3_fat_buf, off);
}

void kfs3_fat_set(int cl, int val) {
    if (cl < 2 || cl >= kfs3_total_cl + 2) { return; }
    let fsec = cl / 128;
    let off = (cl & 127) * 4;
    kfs3_fat_load(fsec);
    kfs_put_u32_buf(kfs3_fat_buf, off, val);
    if (!blk_write_sector(KFS3_FAT_LBA + fsec, kfs3_fat_buf)) { return; }
}

int kfs3_alloc_cluster() {
    if (kfs3_next_free < kfs3_total_cl + 2) {
        let cl = kfs3_next_free;
        kfs3_next_free = kfs3_next_free + 1;
        kfs3_fat_set(cl, KFS3_EOF);
        kfs3_used_cl = kfs3_used_cl + 1;
        return cl;
    }
    let cl = 2;
    let steps = 0;
    while (steps < limit_kfs_clusters()) {
        steps = steps + 1;
        if (cl >= kfs3_total_cl + 2) { return 0; }
        if (kfs3_fat_get(cl) == 0) {
            kfs3_fat_set(cl, KFS3_EOF);
            kfs3_used_cl = kfs3_used_cl + 1;
            return cl;
        }
        cl = cl + 1;
    }
    k_warn_limit("kfs3_alloc");
    return 0;
}

void kfs3_free_chain(int start_cl) {
    let cl = start_cl;
    let steps = 0;
    while (steps < limit_kfs_clusters()) {
        steps = steps + 1;
        if (cl < 2 || cl >= KFS3_EOF) { return; }
        let nxt = kfs3_fat_get(cl);
        kfs3_fat_set(cl, 0);
        if (kfs3_used_cl > 0) { kfs3_used_cl = kfs3_used_cl - 1; }
        cl = nxt;
    }
    k_warn_limit("kfs3_free");
}

void kfs3_write_cluster(int cl, u8* src, int rem) {
    if (cl < 2 || cl >= kfs3_total_cl + 2) { return; }
    let base_lba = kfs3_data_lba + (cl - 2) * KFS3_CL_SECS;
    let s = 0;
    let steps = 0;
    while (steps < limit_swatch()) {
        steps = steps + 1;
        if (s >= KFS3_CL_SECS || rem <= 0) { return; }
        if (rem >= 512) {
            if (!blk_write_sector(base_lba + s, (u8*)((int)src + s * 512))) { return; }
            rem = rem - 512;
        } else {
            kfs_zero_sec();
            buf_copy(kfs_sec, (u8*)((int)src + s * 512), rem);
            if (!blk_write_sector(base_lba + s, kfs_sec)) { return; }
            rem = 0;
        }
        s = s + 1;
    }
    k_warn_limit("kfs3_wcl");
}

void kfs3_read_cluster(int cl, u8* dst, int rem) {
    if (cl < 2 || cl >= kfs3_total_cl + 2) { return; }
    let base_lba = kfs3_data_lba + (cl - 2) * KFS3_CL_SECS;
    let s = 0;
    let steps = 0;
    while (steps < limit_swatch()) {
        steps = steps + 1;
        if (s >= KFS3_CL_SECS || rem <= 0) { return; }
        if (!blk_read_sector(base_lba + s, kfs_sec)) { return; }
        let cp = rem;
        if (cp > 512) { cp = 512; }
        buf_copy((u8*)((int)dst + s * 512), kfs_sec, cp);
        rem = rem - cp;
        s = s + 1;
    }
    k_warn_limit("kfs3_rcl");
}

int kfs3_write_chain(int old_cl, u8* src, int len) {
    if (old_cl >= 2) { kfs3_free_chain(old_cl); }
    if (len <= 0) { return 0; }
    let head = 0;
    let prev = 0;
    let off = 0;
    let steps = 0;
    while (steps < limit_kfs_clusters()) {
        steps = steps + 1;
        if (off >= len) { kfs3_write_super(); return head; }
        let cl = kfs3_alloc_cluster();
        if (cl == 0) { kfs3_write_super(); return head; }
        if (head == 0) { head = cl; }
        if (prev >= 2) { kfs3_fat_set(prev, cl); }
        let rem = len - off;
        if (rem > KFS3_CL_BYTES) { rem = KFS3_CL_BYTES; }
        kfs3_write_cluster(cl, (u8*)((int)src + off), rem);
        prev = cl;
        off = off + KFS3_CL_BYTES;
    }
    k_warn_limit("kfs3_wchain");
    return head;
}

void kfs3_read_chain(int start_cl, u8* dst, int len) {
    let cl = start_cl;
    let off = 0;
    let steps = 0;
    while (steps < limit_kfs_clusters()) {
        steps = steps + 1;
        if (off >= len || cl < 2 || cl >= kfs3_total_cl + 2 || cl >= KFS3_EOF) { return; }
        let rem = len - off;
        if (rem > KFS3_CL_BYTES) { rem = KFS3_CL_BYTES; }
        kfs3_read_cluster(cl, (u8*)((int)dst + off), rem);
        cl = kfs3_fat_get(cl);
        off = off + KFS3_CL_BYTES;
    }
    k_warn_limit("kfs3_rchain");
}

void kfs_write_dir_sec(int sec_idx, int base_slot) {
    kfs_zero_sec();
    let i = 0;
    let steps = 0;
    while (steps < limit_swatch()) {
        steps = steps + 1;
        if (i >= 8) {
            if (!blk_write_sector(KFS3_DIR_LBA + sec_idx, kfs_sec)) { return; }
            return;
        }
        let s = base_slot + i;
        let off = i * 64;
        kfs_put_u32(off, ramfs_used[s]);
        kfs_put_u32(off + 4, ramfs_nlen[s]);
        kfs_put_u32(off + 8, ramfs_dlen[s]);
        kfs_put_u32(off + 12, (ramfs_isdir[s] & 1) | (ramfs_mode[s] << 8));
        kfs_put_u32(off + 16, kfs3_slot_cl[s]);
        buf_copy((u8*)((int)kfs_sec + off + 20), ramfs_name_ptr(s), 44);
        i = i + 1;
    }
    k_warn_limit("kfs_write_dir");
}

void kfs_read_dir_sec(int sec_idx, int base_slot) {
    let ok = blk_read_sector(KFS3_DIR_LBA + sec_idx, kfs_sec);
    if (!ok) { return; }
    let i = 0;
    let steps = 0;
    while (steps < limit_swatch()) {
        steps = steps + 1;
        if (i >= 8) { return; }
        let s = base_slot + i;
        let off = i * 64;
        ramfs_used[s] = kfs_get_u32(off);
        ramfs_nlen[s] = kfs_get_u32(off + 4);
        ramfs_dlen[s] = kfs_get_u32(off + 8);
        let flags = kfs_get_u32(off + 12);
        ramfs_isdir[s] = flags & 1;
        let m = (flags >> 8) & 511;
        if (m == 0) { if (ramfs_isdir[s] != 0) { m = 493; } else { m = 420; } }
        ramfs_mode[s] = m;
        kfs3_slot_cl[s] = kfs_get_u32(off + 16);
        buf_copy(ramfs_name_ptr(s), (u8*)((int)kfs_sec + off + 20), 44);
        i = i + 1;
    }
    k_warn_limit("kfs_read_dir");
}

void kfs_sync_slot(int id) {
    if (kfs_mounted == 0) { return; }
    assert(id >= 0 && id < RAMFS_MAX_FILES);
    if (ramfs_used[id] == 0 || ramfs_isdir[id] != 0 || ramfs_dlen[id] <= 0) {
        if (kfs3_slot_cl[id] >= 2) {
            kfs3_free_chain(kfs3_slot_cl[id]);
            kfs3_slot_cl[id] = 0;
            kfs3_write_super();
        }
    } else {
        kfs3_slot_cl[id] = kfs3_write_chain(kfs3_slot_cl[id], ramfs_slot_ptr(id), ramfs_dlen[id]);
    }
    let sec_idx = id / 8;
    kfs_write_dir_sec(sec_idx, sec_idx * 8);
}

void kfs_load_slot(int id) {
    if (ramfs_used[id] == 0 || ramfs_isdir[id] != 0 || ramfs_dlen[id] <= 0) { return; }
    let len = ramfs_dlen[id];
    if (len > RAMFS_SLOT_BYTES) { len = RAMFS_SLOT_BYTES; }
    kfs3_read_chain(kfs3_slot_cl[id], ramfs_slot_ptr(id), len);
}

void kfs_sync_all() {
    if (kfs_mounted == 0) { return; }
    let i = 0;
    let steps = 0;
    while (steps < limit_ramfs_scan()) {
        steps = steps + 1;
        if (i >= RAMFS_MAX_FILES) { return; }
        if (ramfs_used[i] != 0) { kfs_sync_slot(i); }
        i = i + 1;
    }
    k_warn_limit("kfs_sync_all");
}

void kfs_load_dirs() {
    let d = 0;
    let steps = 0;
    while (steps < limit_kfs_dirs()) {
        steps = steps + 1;
        if (d >= KFS3_DIR_SECS) { return; }
        kfs_read_dir_sec(d, d * 8);
        d = d + 1;
    }
    k_warn_limit("kfs_load_dirs");
}

void kfs_load_all() {
    kfs_load_dirs();
    let i = 0;
    let steps = 0;
    while (steps < limit_ramfs_scan()) {
        steps = steps + 1;
        if (i >= RAMFS_MAX_FILES) { return; }
        kfs_load_slot(i);
        i = i + 1;
    }
    k_warn_limit("kfs_load_all");
}

void kfs3_clear_slots() {
    let i = 0;
    let steps = 0;
    while (steps < limit_ramfs_scan()) {
        steps = steps + 1;
        if (i >= RAMFS_MAX_FILES) { return; }
        kfs3_slot_cl[i] = 0;
        i = i + 1;
    }
    k_warn_limit("kfs3_clr");
}

void kfs3_zero_dirs() {
    kfs_zero_sec();
    let d = 0;
    let steps = 0;
    while (steps < limit_kfs_dirs()) {
        steps = steps + 1;
        if (d >= KFS3_DIR_SECS) { return; }
        if (!blk_write_sector(KFS3_DIR_LBA + d, kfs_sec)) { return; }
        d = d + 1;
    }
    k_warn_limit("kfs3_zdirs");
}

void kfs3_format() {
    let total_secs = (int)blk_total_sectors;
    if (total_secs < 4096) { total_secs = 32768; }
    let avail = total_secs - KFS3_FAT_LBA;
    let est_cl = avail / KFS3_CL_SECS;
    let fsecs = (est_cl + 127) / 128;
    if (fsecs < 1) { fsecs = 1; }
    let data_lba = KFS3_FAT_LBA + fsecs;
    let data_cl = (total_secs - data_lba) / KFS3_CL_SECS;
    if (data_cl < 64) { data_cl = 64; }
    kfs3_total_cl = data_cl;
    kfs3_fat_secs = fsecs;
    kfs3_data_lba = data_lba;
    kfs3_next_free = 2;
    kfs3_used_cl = 0;
    kfs3_fat_zeroed = 0;
    kfs3_fat_cached = -1;
    kfs3_clear_slots();
    kfs3_zero_dirs();
    kfs3_write_super();
}

void kfs_init() {
    kfs_mounted = 0;
    kfs3_fat_cached = -1;
    kfs3_clear_slots();
    if (!blk_init()) {
        vfs_init();
        return;
    }
    kfs_mounted = 1;
    if (blk_read_sector(KFS_SUPER_LBA, kfs_sec) && kfs_get_u32(0) == KFS3_MAGIC && kfs_get_u32(20) == KFS3_DIR_SECS) {
        kfs3_total_cl = kfs_get_u32(12);
        kfs3_fat_secs = kfs_get_u32(28);
        kfs3_data_lba = kfs_get_u32(32);
        kfs3_next_free = kfs_get_u32(36);
        kfs3_used_cl = kfs_get_u32(40);
        kfs3_fat_zeroed = kfs_get_u32(44);
        kfs_load_all();
        return;
    }
    if (blk_mode != 2) {
        kfs_mounted = 0;
        vfs_init();
        return;
    }
    kfs3_format();
    vfs_init();
    kfs_sync_all();
}

int kfs3_open(u8* path, int plen, int flags) {
    let id = vfs_find_rel(path, plen);
    if (id < 0 && (flags & 64) != 0) {
        let rlen = vfs_resolve_path(path, plen, vfs_tmp_path);
        id = ramfs_alloc_slot(vfs_tmp_path, rlen);
    }
    if (id < 0) { return -1; }
    if ((flags & 512) != 0) { ramfs_dlen[id] = 0; kfs_sync_slot(id); }
    let fd = 3;
    let steps = 0;
    while (steps < limit_procs()) {
        steps = steps + 1;
        if (fd >= 16) { return -1; }
        if (kfs3_fd_used[fd] == 0) {
            kfs3_fd_used[fd] = 1;
            kfs3_fd_slot[fd] = id;
            kfs3_fd_pos[fd] = 0;
            return fd;
        }
        fd = fd + 1;
    }
    k_warn_limit("kfs3_open");
    return -1;
}

void kfs3_read_at_pos(int start_cl, int pos, u8* dst, int n) {
    let cl = start_cl;
    let skip = pos / KFS3_CL_BYTES;
    let s = 0;
    let st = 0;
    while (st < limit_kfs_clusters()) {
        st = st + 1;
        if (s >= skip || cl < 2 || cl >= KFS3_EOF) {
            kfs3_read_chain(cl, dst, n);
            return;
        }
        cl = kfs3_fat_get(cl);
        s = s + 1;
    }
    k_warn_limit("kfs3_rd_sk");
}

int kfs3_read(int fd, u8* dst, int count) {
    if (fd < 3 || fd >= 16 || kfs3_fd_used[fd] == 0 || count <= 0) { return -1; }
    let id = kfs3_fd_slot[fd];
    let pos = kfs3_fd_pos[fd];
    let avail = ramfs_dlen[id] - pos;
    if (avail <= 0) { return 0; }
    let n = count;
    if (n > avail) { n = avail; }
    if (pos + n <= RAMFS_SLOT_BYTES) {
        buf_copy(dst, (u8*)((int)ramfs_slot_ptr(id) + pos), n);
    } else if (kfs_mounted != 0 && kfs3_slot_cl[id] >= 2) {
        kfs3_read_at_pos(kfs3_slot_cl[id], pos, dst, n);
    }
    kfs3_fd_pos[fd] = pos + n;
    return n;
}

int kfs3_write(int fd, u8* src, int count) {
    if (fd < 3 || fd >= 16 || kfs3_fd_used[fd] == 0 || count <= 0) { return -1; }
    let id = kfs3_fd_slot[fd];
    let pos = kfs3_fd_pos[fd];
    let n = count;
    if (pos + n > RAMFS_SLOT_BYTES) { n = RAMFS_SLOT_BYTES - pos; }
    if (n <= 0) { return 0; }
    buf_copy((u8*)((int)ramfs_slot_ptr(id) + pos), src, n);
    kfs3_fd_pos[fd] = pos + n;
    if (pos + n > ramfs_dlen[id]) { ramfs_dlen[id] = pos + n; }
    kfs_sync_slot(id);
    return n;
}

int kfs3_seek(int fd, int off, int whence) {
    if (fd < 3 || fd >= 16 || kfs3_fd_used[fd] == 0) { return -1; }
    let id = kfs3_fd_slot[fd];
    let np = off;
    if (whence == 1) { np = kfs3_fd_pos[fd] + off; }
    if (whence == 2) { np = ramfs_dlen[id] + off; }
    if (np < 0) { np = 0; }
    kfs3_fd_pos[fd] = np;
    return np;
}

int kfs3_close(int fd) {
    if (fd < 3 || fd >= 16 || kfs3_fd_used[fd] == 0) { return -1; }
    kfs3_fd_used[fd] = 0;
    return 0;
}
