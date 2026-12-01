#pragma once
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
