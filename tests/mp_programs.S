// Guest programs for test_mp.c: several CPUs at once, at EL1 with the MMU on. Each ends at _mp_end, the dispatcher's stop pc.
    .text
    .p2align 14
    .globl _mp_begin
_mp_begin:

// Stores to a page without pause. x0 where, x1 the stop flag.
    .globl _mp_writer
_mp_writer:
    str x2, [x0]
    add x2, x2, #1
    str x2, [x0]
    add x2, x2, #1
    str x2, [x0]
    add x2, x2, #1
    ldr x3, [x1]
    cbz x3, _mp_writer
    b _mp_end

// Moves that page back and forth between two pages of RAM. After the DSB of each TLBI nothing may reach the page it left.
// x0 its PTE, x1 the PTE for page A, x2 for page B, x3 the TLBI operand, x4 and x5 A and B at their own addresses,
// x8 the stop flag, x9 how long to stay. Out: x6 moves, x7 pages that changed after they were left.
    .globl _mp_remap
_mp_remap:
    ldr x11, [x5]
1:  ldr x12, [x5]
    cmp x12, x11
    cinc x7, x7, ne
    str x2, [x0]
    dsb ish
    tlbi vae1is, x3
    dsb ish
    isb
    ldr x10, [x4]
    mov x13, x9
2:  subs x13, x13, #1
    b.ne 2b
    ldr x12, [x4]
    cmp x12, x10
    cinc x7, x7, ne
    str x1, [x0]
    dsb ish
    tlbi vae1is, x3
    dsb ish
    isb
    ldr x11, [x5]
    mov x13, x9
3:  subs x13, x13, #1
    b.ne 3b
    add x6, x6, #1
    ldr x12, [x8]
    cbz x12, 1b
    b _mp_end

// A spin lock (SWPA, STLR) around two plain counters. x0 the lock, x1 the counters, x2 how many times.
    .globl _mp_lock
_mp_lock:
1:  mov w3, #1
2:  swpa w3, w4, [x0]
    cbz w4, 4f
3:  yield
    ldr w4, [x0]
    cbnz w4, 3b
    b 2b
4:  ldr x5, [x1]
    add x5, x5, #1
    str x5, [x1]
    ldr x6, [x1, #256]
    add x6, x6, #1
    str x6, [x1, #256]
    stlr wzr, [x0]
    subs x2, x2, #1
    b.ne 1b
    b _mp_end

// Message passing: a plain store, then a store-release; a load-acquire, then a plain load. x0 data, x1 flag, x2 the last value.
// Receiver out: x5 times the data was older than the flag.
    .globl _mp_send
_mp_send:
    add x3, x3, #1
    str x3, [x0]
    stlr x3, [x1]
    cmp x3, x2
    b.ne _mp_send
    b _mp_end
    .globl _mp_recv
_mp_recv:
    ldar x3, [x1]
    ldr x4, [x0]
    cmp x4, x3
    cinc x5, x5, lo
    cmp x3, x2
    b.ne _mp_recv
    b _mp_end

// Values written whole are read whole, in each size. x0 where, x1 the stop flag. Reader out: x7 torn ones.
    .globl _mp_whole_store
_mp_whole_store:
    mvn x2, x2
    strh w2, [x0]
    str w2, [x0, #4]
    str x2, [x0, #8]
    stp x2, x2, [x0, #16]
    ldr x3, [x1]
    cbz x3, _mp_whole_store
    b _mp_end
    .globl _mp_whole_load
_mp_whole_load:
    ldrsh x2, [x0]
    ldrsw x3, [x0, #4]
    ldr x4, [x0, #8]
    ldp x5, x6, [x0, #16]
    add x2, x2, #1
    cmp x2, #1
    cinc x7, x7, hi
    add x3, x3, #1
    cmp x3, #1
    cinc x7, x7, hi
    add x4, x4, #1
    cmp x4, #1
    cinc x7, x7, hi
    add x5, x5, #1
    cmp x5, #1
    cinc x7, x7, hi
    add x6, x6, #1
    cmp x6, #1
    cinc x7, x7, hi
    ldr x3, [x1]
    cbz x3, _mp_whole_load
    b _mp_end

    .globl _mp_end
_mp_end:
    nop
    b _mp_end
    .p2align 14
    .globl _mp_finish
_mp_finish:
