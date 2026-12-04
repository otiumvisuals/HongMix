// Shared monitor frame (mc_shared_frame): a reader never gets half a frame while a writer keeps writing.
//   cc -std=gnu11 -O2 -ISources/Core tests/shared_frame_test.c Sources/Core/mc_failover.c -lpthread \
//      -o /tmp/shared_frame_test && /tmp/shared_frame_test
#include "mc_failover.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { W = 1920, H = 1080, STRIDE = W * 4, N = 200 };
static mc_shared_frame *f;
static atomic_int done;

static void *writer(void *arg) {
    (void)arg;
    uint8_t *buf = malloc((size_t)H * STRIDE);
    for (int i = 1; i <= N; i++) { memset(buf, i & 0xFF, (size_t)H * STRIDE); mc_shared_frame_write(f, buf, W, H, STRIDE); usleep(5000); }   /* HongMix: 5 a second; 200 a second here */
    free(buf);
    atomic_store(&done, 1);
    return NULL;
}

int main(void) {
    // shared memory by name (shm_open), never a file: no disk writeback competing with recordings
    char path[32]; snprintf(path, sizeof path, "/hmx-test-sf-%d", (int)getpid());
    f = mc_shared_frame_open(path);
    if (!f) { printf("FAIL: open\n"); return 1; }
    uint8_t *dst = malloc((size_t)H * STRIDE);
    uint32_t w, h, st, seq, last = 0;
    if (mc_shared_frame_read(f, dst, (size_t)H * STRIDE, &w, &h, &st, &seq)) { printf("FAIL: read before any write\n"); return 1; }
    pthread_t t; pthread_create(&t, NULL, writer, NULL);
    int reads = 0, torn = 0;
    while (!atomic_load(&done) || reads == 0) {
        if (!mc_shared_frame_read(f, dst, (size_t)H * STRIDE, &w, &h, &st, &seq)) continue;
        reads++;
        uint8_t v = dst[0];
        for (size_t i = 0; i < (size_t)H * STRIDE; i += 4093) if (dst[i] != v) { torn++; break; }
        if (dst[(size_t)H * STRIDE - 1] != v) torn++;
        if (seq < last) torn++;
        last = seq;
    }
    pthread_join(t, NULL);
    // after the writer stopped (a crashed HongMix): the last frame is still there
    int ok = mc_shared_frame_read(f, dst, (size_t)H * STRIDE, &w, &h, &st, &seq) && dst[0] == (N & 0xFF) && w == W && h == H;
    mc_shared_frame_close(f);
    // the helper opens the same name a second time and sees the frame (a second open must not fail on resize)
    mc_shared_frame *g = mc_shared_frame_open(path);
    int again = g && mc_shared_frame_read(g, dst, (size_t)H * STRIDE, &w, &h, &st, &seq) && dst[0] == (N & 0xFF);
    if (g) mc_shared_frame_close(g);
    mc_shared_unlink(path);
    // the failover header too: opened twice (HongMix + helper), one sees what the other wrote
    char hp[32]; snprintf(hp, sizeof hp, "/hmx-test-fo-%d", (int)getpid());
    mc_failover *a = mc_failover_open(hp), *b = mc_failover_open(hp);
    int header = 0;
    if (a && b) {
        mc_failover_hello(a, 4242, "build-x");
        mc_failover_snapshot snap; mc_failover_read(b, &snap);
        header = snap.pid == 4242;
    }
    mc_shared_unlink(hp);
    printf("reads %d, torn %d, last frame after writer stopped: %s, second open: %s, header shared: %s\n",
           reads, torn, ok ? "ok" : "WRONG", again ? "ok" : "WRONG", header ? "ok" : "WRONG");
    if (torn || !ok || !again || !header || reads < 10) { printf("FAIL\n"); return 1; }
    printf("PASS\n");
    return 0;
}
