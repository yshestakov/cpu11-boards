/ SPDX-License-Identifier: MIT
/ sdmulti - multi-block read (CMD18, CMD12) of the SD card against single-block reads (CMD17), read-only (docs/board-qa7.md; QA7 target vm2_ddr3_sd4 for the 4-bit part). Console output:
/ 1. "CHK DIFF <the different words of each of the first NCHK sectors> <sum> (32) <sum> (5+3) <sum>": the sectors read one by one (CMD17) and by one readmulti of NCHK sectors, by readmulti of 3 sectors from 5 and of 1 sector from 7, compared word by word (0000: the same);
/ 2. "W1 SPD <divider> CLK <hi> <lo> BUS <hi> <lo> M <chunk>": NSEC sectors read with readmulti in chunks of CHUNK sectors, one data line, at each divider of the table `speeds` (CLK, BUS: the wb_timer counters);
/ 3. the same with four lines ("W4 ...", after ACMD6). Loaded from a tape by the boot ROM, start address 01000.

        TMR     = 0177500               / CLK_L, CLK_H, BUS_L, BUS_H, KHZ (wb_timer)
        BUF     = 020000                / NCHK sectors read one by one
        BUFM    = 060000                / the same with readmulti
        NCHK    = 040                   / 32 sectors = 16 KB
        NSEC    = 01000                 / 512 sectors = 256 KB in the speed test
        CHUNK   = 040                   / the sectors of a readmulti in the speed test
        DIVC    = 4                     / the divider of the comparison

        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        mov     $0374, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        mov     $0100000, shdn          / the clock stops between the blocks
        mov     $DIVC, r0
        jsr     pc, setphy
        mov     TMR+010, r0
        mov     $khzmsg, r0
        jsr     pc, puts
        mov     TMR+010, r0
        jsr     pc, put16

        jsr     pc, check               / 1. the data
        mov     $w1msg, wlab            / 2. one line
        jsr     pc, rows
        jsr     pc, set4                / 3. four lines
        jsr     pc, check
        mov     $w4msg, wlab
        jsr     pc, rows
        mov     $endmsg, r0
        jsr     pc, puts
halt1:  br      halt1

/ check: NCHK sectors by readsec into BUF, then by readmulti into BUFM (all at once), then a read of 3 sectors from 5 (1 and 3 sectors); prints the number of the words that differ
check:  mov     $chkmsg, r0
        jsr     pc, puts
        clr     lbal
        clr     lbah
        mov     $BUF, dpt               / the pointer is in memory: readsec returns the status in r4:r5
        mov     $NCHK, secn
1:      mov     dpt, r0
        jsr     pc, readsec
        bcc     2f
        jsr     pc, dbg
        jmp     fail
2:      add     $01000, dpt
        inc     lbal
        dec     secn
        bne     1b
        clr     lbal
        mov     $NCHK, mcnt
        mov     $BUFM, r0
        jsr     pc, readmulti
        bcc     3f
        jsr     pc, dbg
        jmp     fail
3:      mov     $BUF, r4                / compare, the number of the different words of each sector
        mov     $BUFM, r1
        mov     $NCHK, secn
        clr     tot
4:      mov     $0400, r5
        clr     r2
5:      cmp     (r4)+, (r1)+
        beq     6f
        inc     r2
6:      dec     r5
        bne     5b
        add     r2, tot
        mov     r2, r0
        jsr     pc, put16
        dec     secn
        bne     4b
        mov     tot, r0
        jsr     pc, put16
        mov     $part2, r0              / one sector and three sectors from 5, compared with the same part of BUF
        jsr     pc, puts
        mov     $5, lbal
        mov     $3, mcnt
        mov     $BUFM, r0
        jsr     pc, readmulti
        bcc     6f
        jsr     pc, dbg
        jmp     fail
6:      mov     $BUF+05000, r4          / sector 5 of BUF
        mov     $BUFM, r3
        mov     $3*0400, r5
        clr     r2
7:      cmp     (r4)+, (r3)+
        beq     8f
        inc     r2
8:      dec     r5
        bne     7b
        mov     r2, r0
        jsr     pc, put16
        mov     $part3, r0
        jsr     pc, puts
        mov     $7, lbal
        mov     $1, mcnt
        mov     $BUFM, r0
        jsr     pc, readmulti
        bcc     9f
        jsr     pc, dbg
        jmp     fail
9:      mov     $BUF+07000, r4          / sector 7
        mov     $BUFM, r3
        mov     $0400, r5
        clr     r2
10:     cmp     (r4)+, (r3)+
        beq     11f
        inc     r2
11:     dec     r5
        bne     10b
        mov     r2, r0
        jsr     pc, put16
        jmp     crlf

/ rows: the speed of readmulti at each divider of the table, the label of the rows is wlab
rows:   mov     $speeds, spp
2:      mov     *spp, r0                / 0 ends the table
        bne     1f
        rts     pc
1:      jsr     pc, setphy
        jsr     pc, crlf
        mov     wlab, r0
        jsr     pc, puts
        mov     $spdmsg, r0
        jsr     pc, puts
        mov     curn, r0
        jsr     pc, put16
        clr     lbal
        clr     lbah
        mov     $020, secn              / NSEC / CHUNK = 16 reads
        mov     TMR, tstart             / CLK_L first: it latches CLK_H
        mov     TMR+2, tstart+2
        mov     TMR+4, bstart
        mov     TMR+6, bstart+2
3:      mov     $CHUNK, mcnt
        mov     $BUFM, r0
        jsr     pc, readmulti
        bcc     4f
        jsr     pc, dbg
        jmp     fail
4:      add     $CHUNK, lbal
        dec     secn
        bne     3b
        mov     TMR, r4
        mov     TMR+2, r5
        mov     TMR+4, r1
        mov     TMR+6, r2
        sub     tstart, r4              / 32 bit differences
        sbc     r5
        sub     tstart+2, r5
        sub     bstart, r1
        sbc     r2
        sub     bstart+2, r2
        mov     $clkmsg, r0
        jsr     pc, puts
        mov     r5, r0
        jsr     pc, put16
        mov     r4, r0
        jsr     pc, put16
        mov     r1, -(sp)
        mov     r2, -(sp)
        mov     $busmsg, r0
        jsr     pc, puts
        mov     (sp)+, r0
        jsr     pc, put16
        mov     (sp)+, r0
        jsr     pc, put16
        add     $2, spp
        br      2b

banner: .byte   015, 012
        .asciz  "SD card, multi-block read"
khzmsg: .byte   015, 012
        .asciz  "KHZ "
chkmsg: .byte   015, 012
        .asciz  "CHK DIFF "
part2:  .asciz  "(32) "
part3:  .asciz  "(5+3) "
w1msg:  .asciz  "W1 "
w4msg:  .asciz  "W4 "
spdmsg: .asciz  "SPD "
clkmsg: .asciz  "CLK "
busmsg: .asciz  " BUS "
endmsg: .byte   015, 012
        .asciz  "END"
        .byte   015, 012, 0
        .even
speeds: .word   2, 3, 4, 6, 010, 014, 020, 0
spp:    .word   0
wlab:   .word   0
tstart: .word   0, 0
bstart: .word   0, 0
secn:   .word   0
dpt:    .word   0
tot:    .word   0

        .include "sdlib.s"
