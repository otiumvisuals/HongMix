#include "mc_failover.h"
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

struct mc_failover {
    _Atomic uint32_t magic, version;
    _Atomic int32_t pid;
    _Atomic uint64_t frame_seq, frame_ns, pause_until_ns;
    _Atomic uint32_t goodbye, outputs_running;
    char build[64];
};
_Static_assert(sizeof(struct mc_failover) <= 4096, "header fits one page");

/* Shared memory by name (shm_open), not a file: a file mapping gets its dirty pages written back to the disk,
   which competes with recordings (and can stall the render thread's write on a page under writeback). Only
   this user can open it (0600). macOS sizes a shm object once: a second open finds it sized already. */
static int shared_open(const char *name, off_t size) {
    int fd = shm_open(name, O_RDWR | O_CREAT, 0600);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) != 0 || (st.st_size < size && ftruncate(fd, size) != 0)) { close(fd); return -1; }
    return fd;
}

mc_failover *mc_failover_open(const char *path) {
    int fd = shared_open(path, 4096);
    if (fd < 0) return NULL;
    void *p = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    return p == MAP_FAILED ? NULL : (mc_failover *)p;
}

uint64_t mc_failover_now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

void mc_failover_hello(mc_failover *f, int32_t pid, const char *build) {
    if (!f) return;
    strlcpy(f->build, build ? build : "", sizeof f->build);
    atomic_store(&f->goodbye, 0);
    atomic_store(&f->outputs_running, 0);
    atomic_store(&f->pause_until_ns, 0);
    atomic_store(&f->version, MC_FAILOVER_VERSION);
    atomic_store(&f->pid, pid);
    atomic_store(&f->magic, MC_FAILOVER_MAGIC);
}

void mc_failover_frame(mc_failover *f, uint64_t seq) {
    if (!f) return;
    atomic_store_explicit(&f->frame_ns, mc_failover_now_ns(), memory_order_relaxed);
    atomic_store_explicit(&f->frame_seq, seq, memory_order_release);
}

void mc_failover_outputs(mc_failover *f, int running) { if (f) atomic_store(&f->outputs_running, running ? 1 : 0); }
void mc_failover_pause(mc_failover *f, uint64_t until_ns) { if (f) atomic_store(&f->pause_until_ns, until_ns); }
void mc_failover_goodbye(mc_failover *f) { if (f) atomic_store(&f->goodbye, 1); }

void mc_failover_read(mc_failover *f, mc_failover_snapshot *o) {
    memset(o, 0, sizeof *o);
    if (!f) return;
    o->magic = atomic_load(&f->magic);
    o->version = atomic_load(&f->version);
    o->pid = atomic_load(&f->pid);
    o->frame_seq = atomic_load_explicit(&f->frame_seq, memory_order_acquire);
    o->frame_ns = atomic_load_explicit(&f->frame_ns, memory_order_relaxed);
    o->pause_until_ns = atomic_load(&f->pause_until_ns);
    o->goodbye = (int)atomic_load(&f->goodbye);
    o->outputs_running = (int)atomic_load(&f->outputs_running);
    memcpy(o->build, f->build, sizeof o->build);
    o->build[sizeof o->build - 1] = 0;
}

void mc_failover_self_uuid(char out[37]) {
    out[0] = 0;
    const struct mach_header_64 *h = (const struct mach_header_64 *)_dyld_get_image_header(0);
    if (!h || h->magic != MH_MAGIC_64) return;
    const struct load_command *lc = (const struct load_command *)(h + 1);
    for (uint32_t i = 0; i < h->ncmds; i++) {
        if (lc->cmd == LC_UUID) {
            const uint8_t *u = ((const struct uuid_command *)lc)->uuid;
            snprintf(out, 37, "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X",
                     u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]);
            return;
        }
        lc = (const struct load_command *)((const uint8_t *)lc + lc->cmdsize);
    }
}

struct mc_shared_frame {
    _Atomic uint32_t seq;
    uint32_t width, height, stride;
    uint8_t pad[48];
    uint8_t pixels[];
};
#define SF_FILE_BYTES (sizeof(struct mc_shared_frame) + MC_SHARED_FRAME_MAX_BYTES)

mc_shared_frame *mc_shared_frame_open(const char *path) {
    int fd = shared_open(path, (off_t)SF_FILE_BYTES);
    if (fd < 0) return NULL;
    void *p = mmap(NULL, SF_FILE_BYTES, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    return p == MAP_FAILED ? NULL : (mc_shared_frame *)p;
}

void mc_shared_frame_close(mc_shared_frame *f) { if (f) munmap(f, SF_FILE_BYTES); }

int mc_shared_frame_write(mc_shared_frame *f, const void *src, uint32_t width, uint32_t height, uint32_t stride) {
    if (!f || !src || (uint64_t)height * stride > MC_SHARED_FRAME_MAX_BYTES) return -1;
    uint32_t s = atomic_load_explicit(&f->seq, memory_order_relaxed);
    atomic_store_explicit(&f->seq, s | 1u, memory_order_relaxed);        /* odd: writing */
    atomic_thread_fence(memory_order_release);
    f->width = width; f->height = height; f->stride = stride;
    memcpy(f->pixels, src, (size_t)height * stride);
    atomic_store_explicit(&f->seq, (s | 1u) + 1u, memory_order_release); /* even: done */
    return 0;
}

int mc_shared_frame_read(mc_shared_frame *f, void *dst, size_t dst_cap, uint32_t *width, uint32_t *height,
                         uint32_t *stride, uint32_t *seq) {
    if (!f || !dst) return 0;
    for (int tries = 0; tries < 3; tries++) {
        uint32_t s1 = atomic_load_explicit(&f->seq, memory_order_acquire);
        if (s1 == 0) return 0;                       /* never written */
        if (s1 & 1u) { usleep(2000); continue; }     /* being written */
        uint32_t w = f->width, h = f->height, st = f->stride;
        if ((uint64_t)h * st > dst_cap || (uint64_t)h * st > MC_SHARED_FRAME_MAX_BYTES) return 0;
        memcpy(dst, f->pixels, (size_t)h * st);
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(&f->seq, memory_order_relaxed) != s1) continue;
        *width = w; *height = h; *stride = st; *seq = s1;
        return 1;
    }
    return 0;
}

int mc_shared_unlink(const char *name) { return shm_unlink(name); }
