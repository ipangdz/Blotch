#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

// proc_pid_rusage reports CPU time in Mach ticks. On this M2 one tick
// represents 125/3 ns. Ask the running machine instead of assuming a ratio.
static double seconds(const struct rusage_info_v4 *r, mach_timebase_info_data_t tb) {
    return ((double)r->ri_user_time + r->ri_system_time) * tb.numer / tb.denom / 1e9;
}

static int verify(mach_timebase_info_data_t tb) {
    struct rusage_info_v4 before, after;
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&before))
        return 1;
    uint64_t start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);
    uint64_t elapsed;
    do {
        elapsed = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start;
    } while (elapsed < 250000000);
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&after))
        return 1;
    double measured = seconds(&after, tb) - seconds(&before, tb);
    double ratio = measured / (elapsed / 1e9);
    printf("Mach timebase %u/%u, reference %.6f s, converted %.6f s\n",
           tb.numer, tb.denom, elapsed / 1e9, measured);
    return ratio >= .98 && ratio <= 1.02 ? 0 : 1;
}

int main(int argc, char **argv) {
    mach_timebase_info_data_t tb;
    if (mach_timebase_info(&tb) != KERN_SUCCESS || !tb.denom)
        return 1;
    if (argc == 2 && strcmp(argv[1], "--verify") == 0)
        return verify(tb);
    int wakeups = argc > 1 && strcmp(argv[1], "--wakeups") == 0;
    for (int i = wakeups ? 2 : 1; i < argc; i++) {
        struct rusage_info_v4 r = {0};
        if (proc_pid_rusage(atoi(argv[i]), RUSAGE_INFO_V4, (rusage_info_t *)&r) != 0)
            return 1;
        printf("%f %.9f", r.ri_phys_footprint / 1048576., seconds(&r, tb));
        if (wakeups)
            printf(" %llu %llu", (unsigned long long)r.ri_interrupt_wkups,
                   (unsigned long long)r.ri_pkg_idle_wkups);
        putchar('\n');
    }
    return 0;
}
