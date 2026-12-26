/ SPDX-License-Identifier: MIT
/ vm1_psrambench (and vm2_psrambench, the same program with --defsym VM2=1, see build_bench.sh) - the speed of the RAM behind the cache measured with the counters wb_timer (docs/psram.md). Same start as vm1_memtest.s (jmp @#start at address 0).
/ Needs the SoC parameter TIMER = 1 (wb_timer at 0177500: CLK_L, CLK_H, BUS_L, BUS_H, KHZ).
/
/   prints:  K <KHZ>                       the clock of the counters, kHz, hex
/            then one line per test:  <letter> <clock cycles> <bus cycles>   (32-bit hex numbers, CR LF), then @
/   N  register moves only (the cost of the loop and of the instruction fetch, no data access)        3072 iterations of 8 instructions
/   R  read 24576 words sequentially 020000 .. 0157776 (a cache miss every 8 words)
/   W  write the same words (write-allocate: a line is read, a dirty one is written back)
/   H  read 24576 words in a loop over 256 words (all hits in the cache, the code is in other lines)
/   V  write the same 256 words 96 times (write hits in the cache)
/   S  read one word of every line (stride 16 bytes) over the same area: 3072 reads, each a cache miss
/ The counters count the fetches of the instructions as well, so the cycles of N are the base the other lines are compared with.

        TMR     = 0177500
        XCSR    = 0177564
        XBUF    = 0177566
        FIRST   = 020000
        LAST    = 0160000               / the I/O page
        HBASE   = 022000                / 256 words in the lines 64 .. 95 of a 2 KB direct mapped cache, away from the code
        HEND    = 023000

        .text
        . = 0
        .ifdef  VM2
        .word   start, 0340             / the vm2 reads PC and PSW from the words 0 and 2 (assembled with --defsym VM2=1: vm2_psrambench.mem)
        .else
        .word 0137, start               / jmp @#start: the vm1 executes at address 0 after the reset
        .endif
        . = 024
        .word start, 0340

        . = 01000
start:  mov     $01000, sp
        mov     $0113, r3               / 'K'
        jsr     pc, putc
        mov     $040, r3
        jsr     pc, putc
        mov     *$TMR+010, r0
        jsr     pc, puth
        jsr     pc, crlf

        mov     $s0, r4                 / N: no data access
        jsr     pc, snap
        mov     $FIRST, r1
1:      .rept   8
        mov     r1, r0
        .endr
        add     $020, r1
        cmp     r1, $LAST
        bne     1b
        mov     $e0, r4
        jsr     pc, snap
        mov     $0116, r3
        jsr     pc, report

        mov     $s0, r4                 / R: read
        jsr     pc, snap
        mov     $FIRST, r1
1:      .rept   8
        mov     (r1)+, r0
        .endr
        cmp     r1, $LAST
        bne     1b
        mov     $e0, r4
        jsr     pc, snap
        mov     $0122, r3
        jsr     pc, report

        mov     $s0, r4                 / W: write
        jsr     pc, snap
        mov     $FIRST, r1
1:      .rept   8
        mov     r0, (r1)+
        .endr
        cmp     r1, $LAST
        bne     1b
        mov     $e0, r4
        jsr     pc, snap
        mov     $0127, r3
        jsr     pc, report

        mov     $s0, r4                 / H: read, hits
        jsr     pc, snap
        mov     $0140, r2               / 96
2:      mov     $HBASE, r1
1:      .rept   8
        mov     (r1)+, r0
        .endr
        cmp     r1, $HEND
        bne     1b
        dec     r2
        bne     2b
        mov     $e0, r4
        jsr     pc, snap
        mov     $0110, r3
        jsr     pc, report

        mov     $s0, r4                 / V: write, hits
        jsr     pc, snap
        mov     $0140, r2
2:      mov     $HBASE, r1
1:      .rept   8
        mov     r0, (r1)+
        .endr
        cmp     r1, $HEND
        bne     1b
        dec     r2
        bne     2b
        mov     $e0, r4
        jsr     pc, snap
        mov     $0126, r3
        jsr     pc, report

        mov     $s0, r4                 / S: one read per line
        jsr     pc, snap
        mov     $FIRST, r1
1:      .rept   8
        mov     (r1), r0
        add     $020, r1
        .endr
        cmp     r1, $LAST
        bne     1b
        mov     $e0, r4
        jsr     pc, snap
        mov     $0123, r3
        jsr     pc, report

        mov     $0100, r3               / '@'
        jsr     pc, putc
        br      .

snap:   mov     *$TMR, (r4)+            / CLK_L, then CLK_H (latched by the read of CLK_L)
        mov     *$TMR+2, (r4)+
        mov     *$TMR+4, (r4)+          / BUS_L, BUS_H
        mov     *$TMR+6, (r4)+
        rts     pc

report: jsr     pc, putc                / r3: the letter
        mov     $040, r3
        jsr     pc, putc
        mov     e0, r0                  / the clock cycles: e - s
        sub     s0, r0
        mov     e1, r1
        sbc     r1
        sub     s1, r1
        jsr     pc, p32
        mov     $040, r3
        jsr     pc, putc
        mov     e2, r0                  / the bus cycles
        sub     s2, r0
        mov     e3, r1
        sbc     r1
        sub     s3, r1
        jsr     pc, p32
crlf:   mov     $015, r3
        jsr     pc, putc
        mov     $012, r3
        jmp     putc

p32:    mov     r0, -(sp)               / r1:r0 as 8 hex digits
        mov     r1, r0
        jsr     pc, puth
        mov     (sp)+, r0

puth:   mov     $4, r5                  / r0 as 4 hex digits, the top one first
1:      clr     r2
        rol     r0
        rol     r2
        rol     r0
        rol     r2
        rol     r0
        rol     r2
        rol     r0
        rol     r2
        add     $060, r2
        cmp     r2, $072
        blo     2f
        add     $7, r2
2:      mov     r2, r3
        jsr     pc, putc
        dec     r5
        bne     1b
        rts     pc

putc:   tstb    *$XCSR
        bpl     putc
        movb    r3, *$XBUF
        rts     pc

s0:     .word   0
s1:     .word   0
s2:     .word   0
s3:     .word   0
e0:     .word   0
e1:     .word   0
e2:     .word   0
e3:     .word   0
