#include "mc_shared_frame.h"
#include <fcntl.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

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
