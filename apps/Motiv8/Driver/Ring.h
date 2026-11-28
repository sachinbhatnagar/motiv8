// Ring.h: the loopback ring buffer shared by the Motiv8 Bridge (writer) and
// Motiv8 Mic (reader) devices. Pure C11, no Core Audio, so it can be unit
// tested on its own.
//
// Model
// - Frames are indexed by absolute sample time modulo M8_RING_FRAMES.
// - The writer (one IO thread, the bridge) publishes a contiguous valid range
//   [start, end) of sample times. A write whose first sample is not `end`
//   starts a new run (start = t), so older data from a previous run can never
//   leak into a read.
// - The reader returns real samples only for times inside the valid window
//   [max(start, end - M8_RING_WINDOW), end). Everything else is silence: a
//   stopped or stale writer, a reader ahead of the writer, or a reader so far
//   behind that the slot was recycled.
// - M8_RING_GUARD frames at the old end of the ring are never handed out, and
//   each write is split into chunks no larger than the guard. The slots a
//   write overwrites are therefore always outside the window the reader saw,
//   and after copying the reader re-checks the window and blanks anything the
//   writer overtook meanwhile.
// - Range metadata is published through a seqlock. No mutex, no allocation;
//   readers retry a bounded number of times and fall back to silence.
//
// The writer must be a single thread at a time (the HAL serialises IO per
// device). Any number of readers may run concurrently and nothing is consumed
// by a read, so multiple input clients all see the same audio.

#ifndef MOTIV8_RING_H
#define MOTIV8_RING_H

#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

#define M8_RING_FRAMES 65536u                 /* power of two */
#define M8_RING_MASK (M8_RING_FRAMES - 1u)
#define M8_RING_GUARD 8192u                   /* max frames per internal write chunk */
#define M8_RING_WINDOW ((int64_t)(M8_RING_FRAMES - M8_RING_GUARD))
#define M8_RING_READ_RETRIES 16

typedef struct M8Ring {
    float buf[M8_RING_FRAMES];
    _Atomic uint32_t seq;   /* odd while the range is being changed */
    _Atomic int64_t start;  /* first valid sample time of the current run */
    _Atomic int64_t end;    /* one past the last valid sample time */
} M8Ring;

static inline uint32_t m8ring_slot(int64_t sampleTime) {
    return (uint32_t)((uint64_t)sampleTime & (uint64_t)M8_RING_MASK);
}

static inline void m8ring_publish(M8Ring *r, int64_t start, int64_t end) {
    uint32_t s = atomic_load_explicit(&r->seq, memory_order_relaxed);
    atomic_store_explicit(&r->seq, s + 1u, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    atomic_store_explicit(&r->start, start, memory_order_relaxed);
    atomic_store_explicit(&r->end, end, memory_order_relaxed);
    atomic_store_explicit(&r->seq, s + 2u, memory_order_release);
}

/* Returns 1 and the range on a consistent snapshot, 0 if the writer kept
   changing it. */
static inline int m8ring_snapshot(M8Ring *r, int64_t *start, int64_t *end, uint32_t *seqOut) {
    for (int i = 0; i < M8_RING_READ_RETRIES; i++) {
        uint32_t s1 = atomic_load_explicit(&r->seq, memory_order_acquire);
        if (s1 & 1u) continue;
        int64_t st = atomic_load_explicit(&r->start, memory_order_relaxed);
        int64_t en = atomic_load_explicit(&r->end, memory_order_relaxed);
        atomic_thread_fence(memory_order_acquire);
        uint32_t s2 = atomic_load_explicit(&r->seq, memory_order_relaxed);
        if (s1 == s2) {
            *start = st;
            *end = en;
            if (seqOut) *seqOut = s1;
            return 1;
        }
    }
    return 0;
}

static inline void m8ring_window(int64_t start, int64_t end, int64_t *lo, int64_t *hi) {
    int64_t l = end - M8_RING_WINDOW;
    *lo = (start > l) ? start : l;
    *hi = end;
}

/* Empties the ring: every read returns silence until the next write. */
static inline void m8ring_reset(M8Ring *r) {
    m8ring_publish(r, 0, 0);
}

static inline void m8ring_init(M8Ring *r) {
    memset(r->buf, 0, sizeof(r->buf));
    atomic_store_explicit(&r->seq, 0u, memory_order_relaxed);
    atomic_store_explicit(&r->start, 0, memory_order_relaxed);
    atomic_store_explicit(&r->end, 0, memory_order_relaxed);
    atomic_thread_fence(memory_order_seq_cst);
}

static inline void m8ring_copy_in(M8Ring *r, int64_t t, const float *src, uint32_t n) {
    uint32_t slot = m8ring_slot(t);
    uint32_t first = M8_RING_FRAMES - slot;
    if (first > n) first = n;
    memcpy(&r->buf[slot], src, (size_t)first * sizeof(float));
    if (n > first) memcpy(&r->buf[0], src + first, (size_t)(n - first) * sizeof(float));
}

/* Writer: store n frames whose first sample is at sample time t. */
static inline void m8ring_write(M8Ring *r, int64_t t, const float *src, uint32_t n) {
    if (n == 0 || src == NULL) return;
    int64_t start = atomic_load_explicit(&r->start, memory_order_relaxed);
    int64_t end = atomic_load_explicit(&r->end, memory_order_relaxed);
    if (t != end || start == end) {
        /* Discontinuity or empty ring: begin a new run at t. */
        start = t;
        end = t;
        m8ring_publish(r, start, end);
    }
    while (n > 0) {
        uint32_t chunk = n > M8_RING_GUARD ? M8_RING_GUARD : n;
        m8ring_copy_in(r, end, src, chunk);
        end += (int64_t)chunk;
        m8ring_publish(r, start, end);
        src += chunk;
        n -= chunk;
    }
}

static inline void m8ring_zero_outside(float *dst, int64_t t, uint32_t n, int64_t lo, int64_t hi) {
    for (uint32_t i = 0; i < n; i++) {
        int64_t s = t + (int64_t)i;
        if (s < lo || s >= hi) dst[i] = 0.0f;
    }
}

/* Reader: fill n frames starting at sample time t. Never consumes data. */
static inline void m8ring_read(M8Ring *r, int64_t t, float *dst, uint32_t n) {
    if (n == 0 || dst == NULL) return;
    int64_t start, end, lo, hi;
    uint32_t seq1;
    if (!m8ring_snapshot(r, &start, &end, &seq1)) {
        memset(dst, 0, (size_t)n * sizeof(float));
        return;
    }
    m8ring_window(start, end, &lo, &hi);

    int64_t a = t > lo ? t : lo;
    int64_t b = (t + (int64_t)n) < hi ? (t + (int64_t)n) : hi;
    if (a >= b) {
        memset(dst, 0, (size_t)n * sizeof(float));
        return;
    }
    uint32_t off = (uint32_t)(a - t);
    uint32_t cnt = (uint32_t)(b - a);
    if (off > 0) memset(dst, 0, (size_t)off * sizeof(float));
    if (off + cnt < n) memset(dst + off + cnt, 0, (size_t)(n - off - cnt) * sizeof(float));

    uint32_t slot = m8ring_slot(a);
    uint32_t first = M8_RING_FRAMES - slot;
    if (first > cnt) first = cnt;
    memcpy(dst + off, &r->buf[slot], (size_t)first * sizeof(float));
    if (cnt > first) memcpy(dst + off + first, &r->buf[0], (size_t)(cnt - first) * sizeof(float));

    /* Re-check: if the writer moved on while we copied, blank what it may
       have overwritten. A new run (start changed) blanks everything. */
    atomic_thread_fence(memory_order_acquire);
    int64_t start2, end2, lo2, hi2;
    uint32_t seq2;
    if (!m8ring_snapshot(r, &start2, &end2, &seq2)) {
        memset(dst, 0, (size_t)n * sizeof(float));
        return;
    }
    if (seq2 == seq1) return;
    if (start2 != start) {
        memset(dst, 0, (size_t)n * sizeof(float));
        return;
    }
    m8ring_window(start2, end2, &lo2, &hi2);
    if (lo2 > lo) m8ring_zero_outside(dst, t, n, lo2, hi);
}

#endif /* MOTIV8_RING_H */
