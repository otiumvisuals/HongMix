#pragma once
#include <stddef.h>
#include <stdint.h>

/* Shared header between HongMix and its Output Helper (Backstage): a 4 KB file mapped by both processes.
   HongMix writes, the helper reads; plain atomics, no locks. Times are CLOCK_UPTIME_RAW nanoseconds, the
   same clock in both processes. See the doc "HongMix Failover-architectuur v2". */
#define MC_FAILOVER_MAGIC   0x484D464FU   /* 'HMFO' */
#define MC_FAILOVER_VERSION 1

typedef struct mc_failover mc_failover;

/* Maps (and creates when missing) the header at `path`. NULL on failure. */
mc_failover *mc_failover_open(const char *path);
uint64_t mc_failover_now_ns(void);
/* This executable's Mach-O UUID as text (36 chars + NUL): the same for HongMix and its helper copy of one
   build, different for every build. */
void mc_failover_self_uuid(char out[37]);

/* HongMix side */
void mc_failover_hello(mc_failover *f, int32_t pid, const char *build);   /* at launch: pid, build, goodbye cleared */
void mc_failover_frame(mc_failover *f, uint64_t seq);                     /* render thread, every program frame */
void mc_failover_outputs(mc_failover *f, int running);
void mc_failover_pause(mc_failover *f, uint64_t until_ns);                /* 0 = no planned pause */
void mc_failover_goodbye(mc_failover *f);                                 /* before a deliberate quit */

/* Helper side */
typedef struct {
    uint32_t magic, version;
    int32_t pid;
    uint64_t frame_seq, frame_ns, pause_until_ns;
    int goodbye, outputs_running;
    char build[64];
} mc_failover_snapshot;
void mc_failover_read(mc_failover *f, mc_failover_snapshot *out);

/* One monitor's picture shared with the helper: a file mapped by both (sparse: only written pages use disk).
   HongMix writes a few times a second, the helper reads; a sequence number (odd while writing) makes sure a
   read never returns half a frame. BGRA only. */
#define MC_SHARED_FRAME_MAX_BYTES (3840u * 2160u * 4u)
typedef struct mc_shared_frame mc_shared_frame;
mc_shared_frame *mc_shared_frame_open(const char *path);
int mc_shared_unlink(const char *name);                                    /* removes a shared memory name (tests, cleanup) */
void mc_shared_frame_close(mc_shared_frame *f);
/* 0 = written, -1 = too big */
int mc_shared_frame_write(mc_shared_frame *f, const void *src, uint32_t width, uint32_t height, uint32_t stride);
/* Copies the newest whole frame into dst (dst_cap bytes). 1 = copied, 0 = nothing (yet) or busy. *seq = its number. */
int mc_shared_frame_read(mc_shared_frame *f, void *dst, size_t dst_cap, uint32_t *width, uint32_t *height,
                         uint32_t *stride, uint32_t *seq);
