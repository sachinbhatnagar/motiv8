// RingTests.c: unit tests for Ring.h. Pure C, no Core Audio.
// Built and run by scripts/build-driver.sh --test.

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

#include "Ring.h"

static int gFailures = 0;

#define CHECK(cond, ...)                                  \
    do {                                                  \
        if (!(cond)) {                                    \
            fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); \
            fprintf(stderr, __VA_ARGS__);                 \
            fputc('\n', stderr);                          \
            gFailures++;                                  \
        }                                                 \
    } while (0)

static M8Ring gR;

static void ramp(float *dst, int64_t t, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) dst[i] = (float)((t + (int64_t)i) % 1000000 + 1);
}

static int all_zero(const float *b, uint32_t n) {
    for (uint32_t i = 0; i < n; i++)
        if (b[i] != 0.0f) return 0;
    return 1;
}

static int matches_ramp(const float *b, int64_t t, uint32_t n) {
    for (uint32_t i = 0; i < n; i++)
        if (b[i] != (float)((t + (int64_t)i) % 1000000 + 1)) return 0;
    return 1;
}

static void test_write_then_read_same_time(void) {
    float in[512], out[512];
    m8ring_init(&gR);
    ramp(in, 1000, 512);
    m8ring_write(&gR, 1000, in, 512);
    m8ring_read(&gR, 1000, out, 512);
    CHECK(matches_ramp(out, 1000, 512), "same-time read differs");

    // Two readers see the same data (nothing consumed).
    float out2[512];
    m8ring_read(&gR, 1000, out2, 512);
    CHECK(matches_ramp(out2, 1000, 512), "second reader saw different data");

    // Partial overlap: [900, 1412) -> 100 silent frames then data.
    m8ring_read(&gR, 900, out, 512);
    CHECK(all_zero(out, 100), "frames before run start not silent");
    CHECK(matches_ramp(out + 100, 1000, 412), "overlap data wrong");
}

static void test_wraparound(void) {
    static float in[4096], out[4096];
    m8ring_init(&gR);
    // Write continuously across the ring boundary several times.
    int64_t t = (int64_t)M8_RING_FRAMES * 3 - 1500;
    for (int k = 0; k < 40; k++) {
        ramp(in, t, 1024);
        m8ring_write(&gR, t, in, 1024);
        t += 1024;
    }
    int64_t rt = t - 3000; /* straddles nothing special, recent */
    m8ring_read(&gR, rt, out, 2048);
    CHECK(matches_ramp(out, rt, 2048), "recent read after wrap wrong");

    // Read straddling a physical ring boundary.
    int64_t boundary = ((t - 2000) / (int64_t)M8_RING_FRAMES) * (int64_t)M8_RING_FRAMES;
    if (boundary > t - (int64_t)M8_RING_WINDOW + 1000 && boundary + 500 < t) {
        m8ring_read(&gR, boundary - 500, out, 1000);
        CHECK(matches_ramp(out, boundary - 500, 1000), "boundary straddle read wrong");
    }
    // Explicit boundary straddle using a fresh run.
    m8ring_init(&gR);
    int64_t s = (int64_t)M8_RING_FRAMES * 5 - 700;
    ramp(in, s, 4096);
    m8ring_write(&gR, s, in, 4096);
    m8ring_read(&gR, s, out, 4096);
    CHECK(matches_ramp(out, s, 4096), "write across physical boundary wrong");

    // Large single write (bigger than the guard) is chunked correctly.
    static float big[20000], bigOut[20000];
    m8ring_init(&gR);
    ramp(big, 77, 20000);
    m8ring_write(&gR, 77, big, 20000);
    m8ring_read(&gR, 77, bigOut, 20000);
    CHECK(matches_ramp(bigOut, 77, 20000), "chunked large write wrong");
}

static void test_stale_writer_silence(void) {
    float in[512], out[512];
    m8ring_init(&gR);
    ramp(in, 0, 512);
    m8ring_write(&gR, 0, in, 512);

    // Writer stopped; reader keeps going far past it.
    m8ring_read(&gR, 100000, out, 512);
    CHECK(all_zero(out, 512), "read past stale writer not silent");

    // Writer advanced more than the ring: the old range is recycled.
    int64_t t = 512;
    for (int k = 0; k < 200; k++) {
        ramp(in, t, 512);
        m8ring_write(&gR, t, in, 512);
        t += 512;
    }
    m8ring_read(&gR, 0, out, 512);
    CHECK(all_zero(out, 512), "read older than window not silent");

    // Reset (bridge StopIO) => silence even for recent times.
    m8ring_reset(&gR);
    m8ring_read(&gR, t - 512, out, 512);
    CHECK(all_zero(out, 512), "read after reset not silent");

    // Discontinuity: a new run must not expose data from the old run.
    m8ring_init(&gR);
    for (int64_t s = 0; s < 8192; s += 512) {
        ramp(in, s, 512);
        m8ring_write(&gR, s, in, 512);
    }
    int64_t jump = 8192 + 40000;
    ramp(in, jump, 512);
    m8ring_write(&gR, jump, in, 512);
    m8ring_read(&gR, 4096, out, 512);
    CHECK(all_zero(out, 512), "old run visible after discontinuity");
    m8ring_read(&gR, jump, out, 512);
    CHECK(matches_ramp(out, jump, 512), "new run after discontinuity wrong");
}

static void test_reader_ahead_silence(void) {
    float in[512], out[512];
    m8ring_init(&gR);
    m8ring_read(&gR, 0, out, 512);
    CHECK(all_zero(out, 512), "empty ring not silent");

    ramp(in, 5000, 512);
    m8ring_write(&gR, 5000, in, 512);
    m8ring_read(&gR, 5512, out, 512);
    CHECK(all_zero(out, 512), "reader ahead of writer not silent");

    // Reader half ahead: first 256 real, rest silent.
    m8ring_read(&gR, 5256, out, 512);
    CHECK(matches_ramp(out, 5256, 256), "half-ahead data wrong");
    CHECK(all_zero(out + 256, 256), "half-ahead tail not silent");

    // Garbage in the physical slots from long ago stays hidden.
    m8ring_init(&gR);
    for (uint32_t i = 0; i < M8_RING_FRAMES; i++) gR.buf[i] = 123.0f;
    m8ring_read(&gR, 1000, out, 512);
    CHECK(all_zero(out, 512), "raw slot garbage leaked");
}

// Concurrency: a writer thread streams a ramp while a reader thread checks
// that every non-silent sample is exactly the value written for its time.
static _Atomic int gStop = 0;
static _Atomic int64_t gWriterPos = 0;
static _Atomic long gBad = 0;
static _Atomic long gGood = 0;

static void *writer_thread(void *arg) {
    (void)arg;
    float in[512];
    int64_t t = 0;
    while (!atomic_load(&gStop)) {
        ramp(in, t, 512);
        m8ring_write(&gR, t, in, 512);
        t += 512;
        atomic_store(&gWriterPos, t);
    }
    return NULL;
}

static void *reader_thread(void *arg) {
    (void)arg;
    float out[512];
    for (long iter = 0; iter < 400000; iter++) {
        int64_t w = atomic_load(&gWriterPos);
        int64_t t = w - (int64_t)((iter * 7919) % 70000);
        m8ring_read(&gR, t, out, 512);
        for (uint32_t i = 0; i < 512; i++) {
            if (out[i] == 0.0f) continue;
            if (out[i] != (float)((t + (int64_t)i) % 1000000 + 1)) atomic_fetch_add(&gBad, 1);
            else atomic_fetch_add(&gGood, 1);
        }
    }
    atomic_store(&gStop, 1);
    return NULL;
}

static void test_concurrent(void) {
    m8ring_init(&gR);
    pthread_t w, r;
    pthread_create(&w, NULL, writer_thread, NULL);
    pthread_create(&r, NULL, reader_thread, NULL);
    pthread_join(r, NULL);
    pthread_join(w, NULL);
    CHECK(atomic_load(&gBad) == 0, "concurrent reader saw %ld wrong samples", atomic_load(&gBad));
    CHECK(atomic_load(&gGood) > 0, "concurrent reader saw no data");
}

int main(void) {
    test_write_then_read_same_time();
    test_wraparound();
    test_stale_writer_silence();
    test_reader_ahead_silence();
    test_concurrent();
    if (gFailures) {
        fprintf(stderr, "RingTests: %d failure(s)\n", gFailures);
        return 1;
    }
    printf("RingTests: all passed (concurrent good samples: %ld)\n", atomic_load(&gGood));
    return 0;
}
