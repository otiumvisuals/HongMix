#pragma once
#include <stddef.h>
#include <stdint.h>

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
