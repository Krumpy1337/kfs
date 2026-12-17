const RAMFS_MAX_FILES = 256;
const RAMFS_NAME_BYTES = 48;
const RAMFS_SLOT_BYTES = 32768;

static u8 ramfs_names[12288];
static int ramfs_nlen[256];
static u8 ramfs_data[8388608];
static int ramfs_dlen[256];
static int ramfs_used[256];
static int ramfs_isdir[256];
static int ramfs_mode[256];
static u8 vfs_cwd[64];
static int vfs_cwd_len;
static u8 vfs_tmp_path[64];

int vfs_resolve_path(u8* path, int len, u8* out) {
    if (len <= 0) {
        buf_copy(out, vfs_cwd, vfs_cwd_len);
        return vfs_cwd_len;
    }
    if (path[0] == (u8)47) {
        let clen = len;
        if (clen > 47) { clen = 47; }
        buf_copy(out, path, clen);
        return clen;
    }
    if (vfs_cwd_len <= 1) {
        let clen = len;
        if (clen > 47) { clen = 47; }
        buf_copy(out, path, clen);
        return clen;
    }
    let pos = vfs_cwd_len;
    if (pos > 30) { pos = 30; }
    buf_copy(out, vfs_cwd, pos);
    out[pos] = (u8)47;
    pos = pos + 1;
    let rem = 47 - pos;
    let clen = len;
    if (clen > rem) { clen = rem; }
    buf_copy((u8*)((int)out + pos), path, clen);
    return pos + clen;
}

int vfs_find_rel(u8* path, int len) {
    let rlen = vfs_resolve_path(path, len, vfs_tmp_path);
    let id = ramfs_find(vfs_tmp_path, rlen);
    if (id >= 0) { return id; }
    return ramfs_find(path, len);
}

u8* ramfs_name_ptr(int id) {
    return (u8*)((int)ramfs_names + id * RAMFS_NAME_BYTES);
}

u8* ramfs_slot_ptr(int id) {
    return (u8*)((int)ramfs_data + id * RAMFS_SLOT_BYTES);
}

void vfs_mkdir(u8* path, int len) {
    let rlen = vfs_resolve_path(path, len, vfs_tmp_path);
    let id = ramfs_alloc_slot(vfs_tmp_path, rlen);
    if (id < 0) { con_puts("mkdir: filesystem full\n"); return; }
    ramfs_isdir[id] = 1;
    ramfs_dlen[id] = 0;
    kfs_sync_slot(id);
}

void vfs_cd(u8* path, int len) {
    if (len == 0 || buf_eq(path, len, "/") || buf_eq(path, len, "..")) {
        vfs_cwd[0] = (u8)47;
        vfs_cwd_len = 1;
        return;
    }
    let rlen = vfs_resolve_path(path, len, vfs_tmp_path);
    let id = ramfs_find(vfs_tmp_path, rlen);
    if (id < 0 || ramfs_isdir[id] == 0) {
        con_puts("cd: not a directory: ");
        con_put_buf(path, len);
        con_putc((u8)10);
        return;
    }
    buf_copy(vfs_cwd, vfs_tmp_path, rlen);
    vfs_cwd_len = rlen;
}

int ramfs_find(u8* name, int nlen) {
    assert(nlen >= 0);
    let i = 0;
    let steps = 0;
    while (steps < limit_ramfs_scan()) {
        steps = steps + 1;
        if (i >= limit_ramfs_files()) {
            return -1;
        }
        if (ramfs_used[i] != 0 && ramfs_nlen[i] == nlen) {
            if (buf_eq_buf(ramfs_name_ptr(i), nlen, name, nlen)) {
                return i;
            }
        }
        i = i + 1;
    }
    k_warn_limit("ramfs_find");
    return -1;
}

int ramfs_alloc_slot(u8* name, int nlen) {
    let existing = ramfs_find(name, nlen);
    if (existing >= 0) {
        ramfs_dlen[existing] = 0;
        ramfs_isdir[existing] = 0;
        return existing;
    }
    let i = 0;
    let steps = 0;
    while (steps < limit_ramfs_scan()) {
        steps = steps + 1;
        if (i >= limit_ramfs_files()) {
            return -1;
        }
        if (ramfs_used[i] == 0) {
            ramfs_used[i] = 1;
            ramfs_isdir[i] = 0;
            ramfs_mode[i] = 420;
            if (buf_starts_with(name, nlen, "/bin/")) { ramfs_mode[i] = 493; }
            let clen = nlen;
            if (clen > 47) { clen = 47; }
            ramfs_nlen[i] = clen;
            ramfs_dlen[i] = 0;
            buf_copy(ramfs_name_ptr(i), name, clen);
            return i;
        }
        i = i + 1;
    }
    k_warn_limit("ramfs_alloc");
    return -1;
}

void ramfs_seed_file(char* name, char* content) {
    let nlen = cstr_len(name);
    let clen = cstr_len(content);
    let id = ramfs_alloc_slot((u8*)name, nlen);
    if (id < 0) { return; }
    if (clen > RAMFS_SLOT_BYTES - 1) { clen = RAMFS_SLOT_BYTES - 1; }
    buf_copy(ramfs_slot_ptr(id), (u8*)content, clen);
    ramfs_dlen[id] = clen;
}

void vfs_init() {
    vfs_cwd[0] = (u8)47;
    vfs_cwd_len = 1;
    vfs_mkdir((u8*)"/bin", 4);
    vfs_mkdir((u8*)"/etc", 4);
    vfs_mkdir((u8*)"/home", 5);
    vfs_mkdir((u8*)"/src", 4);
    ramfs_seed_file("hello.k", "int main() {\n    print(\"hello from kOS\\n\");\n    return 0;\n}\n");
    ramfs_seed_file("/src/hello.c", "#include <stdio.h>\n\nint main() {\n    int i = 0;\n    while (i < 3) {\n        printf(\"Hello from C on kOS!\\n\");\n        i++;\n    }\n    return 0;\n}\n");
    ramfs_seed_file("/etc/motd", "kOS 0.2.0 (kcore x86_64)\n");
    ramfs_seed_file("/etc/hostname", "kos\n");
    ramfs_seed_file("/etc/version", "kOS 0.2.0 (kcore x86_64)\n");
    ramfs_seed_file("/etc/kpkg.conf", "10.0.0.73\n");
    ramfs_seed_file("/bin/kwm", "kwm 0.2.0 Window Maker desktop for kOS\n");
    ramfs_seed_file("/bin/kterm", "kterm 0.2.0 bash-style color terminal\n");
}

void vfs_print_mode(int isdir, int mode) {
    if (isdir != 0) { con_putc((u8)100); } else { con_putc((u8)45); }
    let m = mode;
    if (m == 0) { if (isdir != 0) { m = 493; } else { m = 420; } }
    if ((m & 256) != 0) { con_putc((u8)114); } else { con_putc((u8)45); }
    if ((m & 128) != 0) { con_putc((u8)119); } else { con_putc((u8)45); }
    if ((m & 64) != 0) { con_putc((u8)120); } else { con_putc((u8)45); }
    if ((m & 32) != 0) { con_putc((u8)114); } else { con_putc((u8)45); }
    if ((m & 16) != 0) { con_putc((u8)119); } else { con_putc((u8)45); }
    if ((m & 8) != 0) { con_putc((u8)120); } else { con_putc((u8)45); }
    if ((m & 4) != 0) { con_putc((u8)114); } else { con_putc((u8)45); }
    if ((m & 2) != 0) { con_putc((u8)119); } else { con_putc((u8)45); }
    if ((m & 1) != 0) { con_putc((u8)120); } else { con_putc((u8)45); }
}

void vfs_ls_one(int i) {
    vga_set_color(0x07);
    vfs_print_mode(ramfs_isdir[i], ramfs_mode[i]);
    con_puts("  ");
    if (ramfs_isdir[i] != 0) {
        vga_set_color(0x0B);
        con_put_buf(ramfs_name_ptr(i), ramfs_nlen[i]);
        con_puts("/\n");
        vga_set_color(0x0F);
        return;
    }
    if ((ramfs_mode[i] & 73) != 0) { vga_set_color(0x0A); } else { vga_set_color(0x0F); }
    con_put_buf(ramfs_name_ptr(i), ramfs_nlen[i]);
    vga_set_color(0x07);
    con_puts(" (");
    con_put_u64((u64)ramfs_dlen[i]);
    con_puts(" B)\n");
    vga_set_color(0x0F);
}

void vfs_ls() {
    let i = 0;
    let steps = 0;
    while (steps < limit_ramfs_scan()) {
        steps = steps + 1;
        if (i >= limit_ramfs_files()) {
            con_puts("-r--r--r--  /proc/cpuinfo\n");
            return;
        }
        if (ramfs_used[i] != 0) { vfs_ls_one(i); }
        i = i + 1;
    }
    k_warn_limit("vfs_ls");
}

void vfs_cat(u8* path, int len) {
    if (buf_eq(path, len, "/proc/cpuinfo") || buf_eq(path, len, "cpuinfo")) {
        cmd_cpuinfo();
        return;
    }
    let id = vfs_find_rel(path, len);
    if (id < 0) {
        con_puts("cat: no such file: ");
        con_put_buf(path, len);
        con_putc((u8)10);
        return;
    }
    con_put_buf_long(ramfs_slot_ptr(id), ramfs_dlen[id]);
}

void vfs_rm(u8* path, int len) {
    let id = vfs_find_rel(path, len);
    if (id < 0) {
        con_puts("rm: no such file: ");
        con_put_buf(path, len);
        con_putc((u8)10);
        return;
    }
    ramfs_used[id] = 0;
    ramfs_dlen[id] = 0;
    ramfs_isdir[id] = 0;
    kfs_sync_slot(id);
    con_puts("removed ");
    con_put_buf(path, len);
    con_putc((u8)10);
}
