#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE
#include <assert.h>
#include <dirent.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

extern int32_t trueos_main(size_t, char **);
void trueos_cabi_poll_once(void);

static size_t guest_allocations;
void *trueos_cabi_alloc(size_t n) { void *p = malloc(n); if (p) ++guest_allocations; return p; }
void *trueos_cabi_calloc(size_t n, size_t s) { void *p = calloc(n, s); if (p) ++guest_allocations; return p; }
void *trueos_cabi_realloc(void *p, size_t n) {
    void *q = realloc(p, n);
    if (!p && q) ++guest_allocations;
    else if (p && !n) --guest_allocations;
    return q;
}
void trueos_cabi_free(void *p) { if (p) { assert(guest_allocations); --guest_allocations; } free(p); }
void *sys_alloc_aligned(size_t n, size_t a) {
    void *p = NULL;
    if (posix_memalign(&p, a, n)) return NULL;
    ++guest_allocations;
    return p;
}
void sys_dealloc(void *p) { trueos_cabi_free(p); }

static size_t vmem_align_up(size_t n) { return (n + (size_t)4095) & ~(size_t)4095; }
void *sys_vmem_reserve(size_t n) {
    if (!n) return NULL;
    void *p = mmap(NULL, vmem_align_up(n), PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (getenv("TRUEOS_TEST_TRACE_VMEM")) fprintf(stderr, "reserve %zu -> %p errno %d\n", n, p, errno);
    return p == MAP_FAILED ? NULL : p;
}
int32_t sys_vmem_commit(void *p, size_t n) {
    if (!n) return 0;
    if (!p) return -1;
    return mprotect(p, vmem_align_up(n), PROT_READ | PROT_WRITE) == 0 ? 0 : -1;
}
int32_t sys_vmem_decommit(void *p, size_t n) {
    if (!n) return 0;
    if (!p) return -1;
    size_t aligned = vmem_align_up(n);
    (void)madvise(p, aligned, MADV_DONTNEED);
    return mprotect(p, aligned, PROT_NONE) == 0 ? 0 : -1;
}
int32_t sys_vmem_release(void *p, size_t n) {
    if (!p || !n) return 0;
    return munmap(p, vmem_align_up(n)) == 0 ? 0 : -1;
}

void trueos_cabi_write(uint32_t stream, const void *p, size_t n) {
    if (!getenv("TRUEOS_TEST_QUIET")) fwrite(p, 1, n, stream == 2 ? stderr : stdout);
}
int32_t trueos_cabi_blueprint_stop_control_v1(uint32_t op) { return 0; }
int32_t trueos_cabi_blueprint_shutdown(const void *p, size_t n) { return 0; }
int32_t trueos_cabi_blueprint_launch_script_v1(const void *p, size_t n) { return 0; }
uint64_t trueos_time_monotonic_nanos(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + ts.tv_nsec;
}
uint64_t trueos_time_unix_nanos(void) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + ts.tv_nsec;
}

intptr_t trueos_cabi_env_get_v1(const void *key, size_t key_len, void *out, size_t cap) {
    char name[128];
    assert(key_len < sizeof(name));
    memcpy(name, key, key_len);
    name[key_len] = 0;
    const char *value = getenv(name);
    if (!value) return -1;
    size_t len = strlen(value);
    if (!out) return (intptr_t)len;
    if (cap < len) return -1;
    memcpy(out, value, len);
    return (intptr_t)len;
}
intptr_t trueos_cabi_env_current_dir(void *out, size_t cap) {
    char path[4096];
    assert(getcwd(path, sizeof(path)));
    size_t len = strlen(path);
    if (!out) return (intptr_t)len;
    if (cap < len) return -1;
    memcpy(out, path, len);
    return (intptr_t)len;
}

int32_t trueos_cabi_blueprint_terminal_lease_current_v1(uint64_t ready, uint64_t *epoch) { return -20; }
int32_t trueos_cabi_blueprint_terminal_lease_release_v1(uint64_t epoch, uint64_t *ticket) { return -20; }
int32_t trueos_cabi_blueprint_terminal_surface_snapshot_v1(uint64_t *g, uint32_t *c, uint32_t *r) { return -20; }
int32_t trueos_cabi_shell_attached_read_byte(void) { return -1; }
int32_t trueos_cabi_shell_attached_read_v1(void *p, size_t n) { return -1; }
int32_t trueos_cabi_shell_attached_observe_v1(void *p, size_t n) { return 0; }
int32_t trueos_cabi_shell_attached_wait_after_v1(uint64_t generation) { return 0; }
void trueos_cabi_sleep_ms(uint64_t ms) { trueos_cabi_poll_once(); }

typedef struct {
    uint32_t id;
    int kind, ready, error;
    char path[4096], other[4096];
    unsigned char *bytes;
    size_t size, offset, committed;
} Operation;
static Operation operations[64];
static uint32_t next_id;
static size_t live, polls, discarded;

static Operation *get(uint32_t id) {
    for (size_t i = 0; i < 64; ++i) if (operations[i].id == id) return &operations[i];
    assert(!"invalid async operation ID");
    return NULL;
}
static Operation *start(int kind, const void *path, size_t len) {
    assert(len < sizeof(operations[0].path));
    if (kind == 1) {
        assert(!getenv("TRUEOS_TEST_PROJECT_FILES_FROM_MEMORY") ||
               (memcmp(path, "/ide-source", 11) && !strstr((const char *)path, "/source/")));
    }
    for (size_t i = 0; i < 64; ++i) if (!operations[i].id) {
        Operation *op = &operations[i];
        memset(op, 0, sizeof(*op));
        op->id = ++next_id;
        op->kind = kind;
        memcpy(op->path, path, len);
        ++live;
        return op;
    }
    assert(!"async operation leak");
    return NULL;
}
static void put_le32(unsigned char *p, uint32_t v) {
    for (int i = 0; i < 4; ++i) p[i] = (unsigned char)(v >> (8 * i));
}
static void put_le64(unsigned char *p, uint64_t v) {
    for (int i = 0; i < 8; ++i) p[i] = (unsigned char)(v >> (8 * i));
}
static void complete(Operation *op) {
    if (op->kind == 1) {
        FILE *file = fopen(op->path, "rb");
        if (!file) { op->error = -8; return; }
        fseek(file, 0, SEEK_END);
        op->size = (size_t)ftell(file);
        rewind(file);
        op->bytes = malloc(op->size ? op->size : 1);
        assert(op->bytes);
        if (fread(op->bytes, 1, op->size, file) != op->size) op->error = -2;
        fclose(file);
    } else if (op->kind == 3) {
        DIR *dir = opendir(op->path);
        if (!dir) { op->error = -8; return; }
        op->bytes = calloc(1, 65536);
        memcpy(op->bytes, "TDL2", 4);
        size_t pos = 12;
        uint32_t count = 0;
        struct dirent *entry;
        while ((entry = readdir(dir))) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            size_t len = strlen(entry->d_name);
            assert(pos + 8 + len <= 65536);
            op->bytes[pos] = entry->d_type == DT_DIR ? 2 : 1;
            op->bytes[pos + 2] = (unsigned char)len;
            op->bytes[pos + 3] = (unsigned char)(len >> 8);
            op->bytes[pos + 4] = op->bytes[pos] == 1 ? 1 : 0;
            memcpy(op->bytes + pos + 8, entry->d_name, len);
            pos += 8 + len;
            ++count;
        }
        closedir(dir);
        put_le32(op->bytes + 8, count);
        op->size = pos;
    } else if (op->kind == 5) {
        for (char *part = op->path + 1; *part; ++part) {
            if (*part != '/') continue;
            *part = 0;
            mkdir(op->path, 0755);
            *part = '/';
        }
        if (mkdir(op->path, 0755)) {
            struct stat st;
            if (stat(op->path, &st) || !S_ISDIR(st.st_mode)) op->error = -2;
        }
    } else if (op->kind == 6) {
        struct stat st;
        if (stat(op->path, &st)) { op->error = -8; return; }
        op->size = 32;
        op->bytes = calloc(1, 32);
        op->bytes[0] = S_ISDIR(st.st_mode) ? 2 : 1;
        put_le64(op->bytes + 4, (uint64_t)st.st_size);
        put_le64(op->bytes + 12, (uint64_t)st.st_ino);
        put_le32(op->bytes + 20, (uint32_t)st.st_dev);
        put_le64(op->bytes + 24, (uint64_t)st.st_mtim.tv_sec);
    } else if (op->kind == 7) {
        if (rename(op->path, op->other)) op->error = -2;
    } else {
        assert(op->kind == 4 && op->committed && op->offset == op->size);
        FILE *file = fopen(op->path, "wb");
        if (!file) { op->error = -2; return; }
        if (fwrite(op->bytes, 1, op->size, file) != op->size) op->error = -2;
        if (fclose(file)) op->error = -2;
    }
}
void trueos_cabi_poll_once(void) {
    ++polls;
    for (size_t i = 0; i < 64; ++i) {
        Operation *op = &operations[i];
        if (!op->id || op->ready || (op->kind == 4 && !op->committed)) continue;
        complete(op);
        op->ready = 1;
    }
}
int32_t trueos_cabi_async_fs_create_dir_all_start(const void *p, size_t n) { return (int32_t)start(5, p, n)->id; }
int32_t trueos_cabi_async_fs_read_start(const void *p, size_t n) { return (int32_t)start(1, p, n)->id; }
int32_t trueos_cabi_async_fs_typed_list_dir_start(const void *p, size_t n) { return (int32_t)start(3, p, n)->id; }
int32_t trueos_cabi_async_fs_metadata_start_v2(const void *p, size_t n) { return (int32_t)start(6, p, n)->id; }
int32_t trueos_cabi_async_fs_rename_start_v2(
    const void *old, size_t old_len, const void *new_path, size_t new_len, size_t flags
) {
    Operation *op = start(7, old, old_len);
    assert(new_len < sizeof(op->other));
    memcpy(op->other, new_path, new_len);
    return (int32_t)op->id;
}
int32_t trueos_cabi_async_fs_status(uint32_t id) {
    Operation *op = get(id);
    assert(op->kind != 4 || op->committed);
    return !op->ready ? 0 : (op->error ? op->error : 1);
}
intptr_t trueos_cabi_async_fs_result_len(uint32_t id) {
    Operation *op = get(id);
    assert(op->ready && !op->error);
    return (intptr_t)op->size;
}
intptr_t trueos_cabi_async_fs_result_read(uint32_t id, size_t offset, void *out, size_t cap) {
    Operation *op = get(id);
    assert(op->ready && !op->error && offset <= op->size);
    size_t count = op->size - offset;
    if (count > cap) count = cap;
    if (count > 37) count = 37;
    memcpy(out, op->bytes + offset, count);
    return (intptr_t)count;
}
int32_t trueos_cabi_async_fs_write_begin(const void *p, size_t n, size_t size) {
    Operation *op = start(4, p, n);
    op->bytes = malloc(size ? size : 1);
    assert(op->bytes);
    op->size = size;
    return (int32_t)op->id;
}
int32_t trueos_cabi_async_fs_write_chunk(uint32_t id, size_t offset, const void *p, size_t n) {
    Operation *op = get(id);
    assert(op->kind == 4 && !op->committed && op->offset == offset && n <= op->size - offset);
    memcpy(op->bytes + offset, p, n);
    op->offset += n;
    return 0;
}
int32_t trueos_cabi_async_fs_write_commit(uint32_t id) {
    Operation *op = get(id);
    assert(op->kind == 4 && !op->committed && op->offset == op->size);
    op->committed = 1;
    return 0;
}
int32_t trueos_cabi_async_fs_discard(uint32_t id) {
    Operation *op = get(id);
    free(op->bytes);
    memset(op, 0, sizeof(*op));
    --live;
    ++discarded;
    return 0;
}
int32_t trueos_cabi_archive_unpack_start(const void *a, size_t an, const void *d, size_t dn) { return -20; }
int32_t trueos_cabi_archive_status(uint32_t id) { return -20; }
int32_t trueos_cabi_archive_discard(uint32_t id) { return 0; }

int main(int argc, char **argv) {
    int status = trueos_main((size_t)argc, argv);
    assert(live == 0);
    if (next_id) assert(polls && discarded == next_id);
    return status;
}
