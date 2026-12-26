/ SPDX-License-Identifier: MIT
/ memsoak - a soak test of the RAM behind the SDRAM / DDR3 cache for all seven CPUs, loaded from a tape (docs/mem_ctrl.md): 48 KB (020000 .. 0157776) are much
/ more than the 8 KB cache, so every pass is full of line fills and write-backs. A pass writes the word at an address as address + seed, verifies it forward, then backward,
/ and the seed changes after every pass (+0123457). It prints one character per pass on the console: P - all words right, E - at least one bad word. No banner, no input.
/ The vectors 4 .. 0374 point to an RTI (a timer interrupt does no harm); the start address of the tape is 01000.

        XCSR    = 0177564
        XBUF    = 0177566
        FIRST   = 020000
        LAST    = 0160000               / the I/O page

        .text
        . = 01000
start:  mov     $01000, sp
        mov     $4, r1                  / every vector: PC = rti, PSW = 0340
1:      mov     $trap, (r1)+
        mov     $0340, (r1)+
        cmp     r1, $0400
        bne     1b
        clr     r2                      / the seed

pass:   mov     $FIRST, r1              / write pass
1:      mov     r1, r0
        add     r2, r0
        mov     r0, (r1)+
        cmp     r1, $LAST
        bne     1b

        clr     r4                      / the number of bad words
        mov     $FIRST, r1              / forward verify
2:      mov     r1, r0
        add     r2, r0
        cmp     (r1)+, r0
        beq     3f
        inc     r4
3:      cmp     r1, $LAST
        bne     2b

        mov     $LAST, r1               / backward verify
4:      mov     -(r1), r5
        mov     r1, r0
        add     r2, r0
        cmp     r5, r0
        beq     5f
        inc     r4
5:      cmp     r1, $FIRST
        bne     4b

        mov     $0120, r3               / 'P'
        tst     r4
        beq     6f
        mov     $0105, r3               / 'E'
6:      jsr     pc, putc
        add     $0123457, r2
        br      pass

putc:   tstb    *$XCSR
        bpl     putc
        movb    r3, *$XBUF
        rts     pc

trap:   rti
