// Several CPUs on the same memory: what one does must reach the others whole, in order, and not after macOS was told that
// the page it went through is gone. With more threads than cores, so that the host takes CPUs off in the middle of things,
// as iOS does. HV_TLBI_WAIT=0 runs the engine as it was before it waited for accesses under way: the first test then fails.
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "dispatch.h"
#include "machine.h"
#include "mmu.h"

extern const char mp_begin[], mp_finish[], mp_end[], mp_writer[], mp_remap[], mp_lock[], mp_send[], mp_recv[], mp_whole_store[],
    mp_whole_load[];

#define PAGE 16384ull
#define CPUS 6
#define PT_PA 0x80000000ull
#define DATA_PA 0x40000000ull
#define WINDOW 0x200000000ull
#define DATA_PAGES 8

static HvMachine m;
static HvCpu cpus[CPUS];
static uint8_t *data, *pt;
static uint64_t pt_next, root;
static volatile int hogging = 1;

static uint64_t *pt_host(uint64_t pa) { return (uint64_t *)(void *)(pt + (pa - PT_PA)); }

static uint64_t pt_alloc(void) {
    uint64_t pa = PT_PA + pt_next;
    pt_next += PAGE;
    memset(pt_host(pa), 0, PAGE);
    return pa;
}

/* 16 KB granule, 48-bit VA; EL1 read and write, normal memory. Returns the PTE's address in guest RAM. */
static uint64_t map(uint64_t va, uint64_t pa) {
    uint64_t table = root;
    for (int level = 0; level < 3; level++) {
        uint64_t *e = &pt_host(table)[(va >> (14 + 11 * (3 - level))) & 0x7ff];
        if (!(*e & 1)) *e = pt_alloc() | 3;
        table = *e & 0x0000ffffffffc000ull;
    }
    uint64_t at = table + ((va >> 14) & 0x7ff) * 8;
    *pt_host(at) = pa | 3 | 3u << 8 | 1u << 10;
    return at;
}

static void *hog(void *arg) {
    while (hogging) (void)arg;
    return NULL;
}

static void *cpu_main(void *arg) {
    int r = hv_run(arg);
    if (r != HV_EXIT_HALT) printf("  cpu %u: stopped with %d\n", ((HvCpu *)arg)->index, r);
    return (void *)(intptr_t)(r != HV_EXIT_HALT);
}

static HvCpu *ready(int i, const char *program) {
    HvCpu *c = &cpus[i];
    hv_cpu_reset_index(c, &m, (uint32_t)i);
    c->mair_el1 = 0xff;
    c->tcr_el1 = 16 | 2u << 14 | 1u << 23 | 5ull << 32;
    c->ttbr0_el1 = root;
    c->sctlr_el1 |= 1 | 1u << 2 | 1u << 12;
    c->cpacr_el1 = 3u << 20;
    c->pc = (uint64_t)(uintptr_t)program;
    hv_tlb_flush(c);
    return c;
}

/* Runs CPUs 0 to n - 1 until they all end; sets *stop after `seconds`, if there is one. Returns nonzero if one went wrong. */
static int run_all(int n, volatile uint64_t *stop, int seconds) {
    pthread_t t[CPUS];
    pthread_attr_t a;
    pthread_attr_init(&a);
    pthread_attr_setstacksize(&a, 16 << 20);
    for (int i = 0; i < n; i++) pthread_create(&t[i], &a, cpu_main, &cpus[i]);
    if (stop) {
        sleep((unsigned)seconds);
        *stop = 1;
    }
    int bad = 0;
    for (int i = 0; i < n; i++) {
        void *r;
        pthread_join(t[i], &r);
        bad |= r != NULL;
    }
    return bad;
}

int main(int argc, char **argv) {
    int seconds = argc > 1 ? atoi(argv[1]) : 8, failed = 0;
    setvbuf(stdout, NULL, _IONBF, 0);
    alarm(600); /* a deadlock must not hang the build */
    if (hv_machine_init(&m, 8 << 20) != 0) return 1;
    data = aligned_alloc(PAGE, DATA_PAGES * PAGE);
    pt = aligned_alloc(PAGE, 32 * PAGE);
    memset(data, 0, DATA_PAGES * PAGE);
    uint64_t code = (uint64_t)(uintptr_t)mp_begin, code_size = (uint64_t)(mp_finish - mp_begin);
    hv_machine_add_ram(&m, code, code_size, (void *)(uintptr_t)mp_begin, 1);
    hv_machine_add_ram(&m, DATA_PA, DATA_PAGES * PAGE, data, 0);
    hv_machine_add_ram(&m, PT_PA, 32 * PAGE, pt, 0);
    root = pt_alloc();
    for (uint64_t o = 0; o < code_size; o += PAGE) map(code + o, code + o);
    for (uint64_t o = 0; o < DATA_PAGES; o++) map(DATA_PA + o * PAGE, DATA_PA + o * PAGE);
    uint64_t pte = map(WINDOW, DATA_PA + PAGE);
    for (uint64_t o = 0; o < 32; o++) map(PT_PA + o * PAGE, PT_PA + o * PAGE);
    m.stop_pc = (uint64_t)(uintptr_t)mp_end;

    pthread_t hogs[64];
    int nhogs = (int)sysconf(_SC_NPROCESSORS_ONLN) * 2;
    if (nhogs > 64) nhogs = 64;
    for (int i = 0; i < nhogs; i++) pthread_create(&hogs[i], NULL, hog, NULL);

    volatile uint64_t *stop = (volatile uint64_t *)(void *)data;
    for (int slow = 0; slow < 2; slow++) {
        m.slow_mem = slow;
        hv_flush_blocks(&m);
        const char *way = slow ? "C slow path" : "fast path";

        *stop = 0;
        uint64_t a = DATA_PA + PAGE, b = DATA_PA + 2 * PAGE, *entry = pt_host(pte), bits = *entry & ~0x0000ffffffffc000ull;
        *entry = a | bits;
        HvCpu *c = ready(0, mp_remap);
        c->x[0] = pte, c->x[1] = a | bits, c->x[2] = b | bits, c->x[3] = WINDOW >> 12, c->x[4] = a, c->x[5] = b;
        c->x[8] = DATA_PA, c->x[9] = 2000;
        for (int i = 1; i < 4; i++) {
            c = ready(i, mp_writer);
            c->x[0] = WINDOW, c->x[1] = DATA_PA;
        }
        int bad = run_all(4, stop, seconds);
        uint64_t late = cpus[0].x[7];
        printf("%-30s %-12s: %llu moves, %llu stores that came late%s\n", "a page taken away", way, (unsigned long long)cpus[0].x[6],
               (unsigned long long)late, bad || late ? "  FAIL" : "  ok");
        failed += bad || late || !cpus[0].x[6];

        uint64_t n = slow ? 100000 : 1000000, *lock = (uint64_t *)(void *)(data + 3 * PAGE), *count = lock + 64;
        memset(lock, 0, PAGE);
        for (int i = 0; i < CPUS; i++) {
            c = ready(i, mp_lock);
            c->x[0] = DATA_PA + 3 * PAGE, c->x[1] = c->x[0] + 512, c->x[2] = n;
        }
        bad = run_all(CPUS, NULL, 0);
        int wrong = count[0] != n * CPUS || count[32] != n * CPUS;
        printf("%-30s %-12s: %llu and %llu of %llu%s\n", "counters under a lock", way, (unsigned long long)count[0],
               (unsigned long long)count[32], (unsigned long long)(n * CPUS), bad || wrong ? "  FAIL" : "  ok");
        failed += bad || wrong;

        memset(data + 4 * PAGE, 0, 2 * PAGE);
        uint64_t last = slow ? 5000000 : 50000000;
        for (int i = 0; i < 2; i++) {
            c = ready(i, i ? mp_recv : mp_send);
            c->x[0] = DATA_PA + 4 * PAGE, c->x[1] = DATA_PA + 5 * PAGE, c->x[2] = last;
            c->x[3] = c->x[5] = 0;
        }
        bad = run_all(2, NULL, 0);
        printf("%-30s %-12s: %llu messages, %llu before their data%s\n", "store-release, load-acquire", way, (unsigned long long)last,
               (unsigned long long)cpus[1].x[5], bad || cpus[1].x[5] ? "  FAIL" : "  ok");
        failed += bad || cpus[1].x[5];

        *stop = 0;
        memset(data + 6 * PAGE, 0, PAGE);
        for (int i = 0; i < 2; i++) {
            c = ready(i, i ? mp_whole_load : mp_whole_store);
            c->x[0] = DATA_PA + 6 * PAGE, c->x[1] = DATA_PA;
        }
        bad = run_all(2, stop, seconds / 2 + 1);
        printf("%-30s %-12s: %llu torn values%s\n", "values whole in every size", way, (unsigned long long)cpus[1].x[7],
               bad || cpus[1].x[7] ? "  FAIL" : "  ok");
        failed += bad || cpus[1].x[7];
    }
    hogging = 0;
    printf("several CPUs: %d failures\n", failed);
    return failed != 0;
}
