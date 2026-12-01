#include "mc_failover.h"
#include <fcntl.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/mman.h>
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

mc_failover *mc_failover_open(const char *path) {
    int fd = open(path, O_RDWR | O_CREAT, 0644);
    if (fd < 0) return NULL;
    if (ftruncate(fd, 4096) != 0) { close(fd); return NULL; }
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
