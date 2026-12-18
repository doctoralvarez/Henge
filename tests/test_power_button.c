/* The power button as macOS sees it: pin 3 of the PL061, one interrupt for a press. */
#include "pl061.h"
#undef NDEBUG
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>

static uint64_t (*reg_read)(void *, uint64_t, unsigned);
static void (*reg_write)(void *, uint64_t, uint64_t, unsigned);
static int line, raised;

int hv_machine_add_mmio(HvMachine *m, uint64_t pa, uint64_t size, void *opaque, uint64_t (*read)(void *, uint64_t, unsigned),
                        void (*write)(void *, uint64_t, uint64_t, unsigned), const char *name) {
    (void)m, (void)pa, (void)size, (void)opaque, (void)name;
    reg_read = read;
    reg_write = write;
    return 0;
}
void hv_gicv3_set_irq(HvGic *gic, int intid, int level) {
    (void)gic;
    assert(intid == 37);
    if (level && !line) raised++;
    line = level;
}

int main(void) {
    HvPl061 *g = hv_pl061_create(NULL, NULL, 0, 37);
    /* Before macOS has set it up: nobody listens, and a press interrupts nothing. */
    assert(!hv_pl061_listening(g, 3));
    hv_pl061_set_input(g, 3, 1);
    hv_pl061_set_input(g, 3, 0);
    assert(raised == 0);
    reg_write(g, 0x41c, 0xff, 4);
    /* Set up for a rising edge: one interrupt for the press, none for letting go, and again for the next press. */
    reg_write(g, 0x40c, 1u << 3, 4);
    reg_write(g, 0x41c, 0xff, 4);
    reg_write(g, 0x410, 1u << 3, 4);
    assert(hv_pl061_listening(g, 3) && !hv_pl061_listening(g, 2));
    for (int press = 1; press <= 2; press++) {
        hv_pl061_set_input(g, 3, 1);
        assert(raised == press && line == 1);
        assert(reg_read(g, (1u << 3) << 2, 4) == 1u << 3);
        assert(reg_read(g, 0x418, 4) == 1u << 3);
        reg_write(g, 0x41c, 1u << 3, 4);
        assert(line == 0);
        hv_pl061_set_input(g, 3, 0);
        assert(raised == press && line == 0);
        assert(reg_read(g, (1u << 3) << 2, 4) == 0);
    }
    free(g);
    puts("power button ok");
    return 0;
}
