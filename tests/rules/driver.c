// One identical caller for all three sets of exported 64-bit rules. No UI,
// I/O, input generation or startup in the timed loop.
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

typedef uint64_t U;
extern U an_dark_ink(U, U), an_glass_tint(U, U), an_priority(U);
extern U an_panel_source(U, U, U, U), an_battery_event(U, U, U), an_remaining(U, U);
extern U an_clip_allowed(U, U, U), an_wave_step(U, U);

enum { rows = 8192, passes = 256 };
typedef struct {
    U light, ink, kind, web, system, local, detached, prev, now, change, expires,
      tick, blocked, count, sensitive, history, loss;
} Input;
static Input data[rows];
static U seed = 57;
static U sample(U bound) {
    seed = seed * 6364136223846793005ULL + 1442695040888963407ULL;
    return (seed >> 32) % bound;
}
static U source(void) { return sample(2) ? sample(2) : 2 + sample(100); }

uint8_t an_bench(void) {
    for (int i = 0; i < rows; ++i) {
        data[i] = (Input){sample(101),sample(2),sample(6),source(),source(),source(),sample(2),
                         sample(103),sample(103),sample(10)==0,sample(7200),sample(7200),
                         sample(8)==0,sample(48000),sample(10)==0,sample(1ULL<<40),sample(1000)};
    }
    // Write all eight results per input for exact comparison before measuring.
    int verify = getenv("BLOTCH_VERIFY_RULES") != NULL;
    U start = 0, sum = 0;
    for (int pass = -8; pass < passes; ++pass) {
        if (pass == 0) {
            sum = 0;
            start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        }
        for (int i = 0; i < rows; ++i) {
            const Input *v = &data[i];
            U ink = an_dark_ink(v->light, v->ink);
            U values[] = {ink, an_glass_tint(v->light, ink), an_priority(v->kind),
                          an_panel_source(v->web, v->system, v->local, v->detached),
                          an_battery_event(v->prev, v->now, v->change),
                          an_remaining(v->expires, v->tick),
                          an_clip_allowed(v->blocked, v->count, v->sensitive),
                          an_wave_step(v->history, v->loss)};
            if (verify) {
                if (fwrite(values, sizeof(values), 1, stdout) != 1) return 2;
            } else {
                for (int k = 0; k < 8; ++k) sum += values[k];
            }
        }
        if (verify) return 0;
    }
    U elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
    printf("%.4f %" PRIu64 "\n", (double)elapsed / (rows * passes), sum);
    return 0;
}
#ifndef BLOOD_ENTRY
int main(void) { return an_bench(); }
#endif
