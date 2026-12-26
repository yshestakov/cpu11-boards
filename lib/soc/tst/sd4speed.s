/ SPDX-License-Identifier: MIT
/ sd4speed - the 4-bit SD mode against the 1-bit mode (docs/board-qa7.md; needs wb_sdio with NUMIO = 4: the QA7 target vm2_ddr3_sd4) on the first sectors of the card; read-only. Console output:
/ 1. "W1 SPD <divider> CLK <hi> <lo> BUS <hi> <lo>" for each divider of the table `speeds`: NSEC sectors read one by one (CMD17) with one data line (CLK, BUS: the counters of wb_timer, clock cycles and bus cycles of the CPU);
/ 2. "SUM1 <x> SUM4 <y> SAME" (or "DIFF"): a checksum of the first NCHK sectors read with one line and with four (ACMD6 and the PHY register in between); the bytes must be the same;
/ 3. "W4 SPD ..." the same as 1. with four lines. Loaded from a tape by the boot ROM, start address 01000.

        TMR     = 0177500               / CLK_L, CLK_H, BUS_L, BUS_H, KHZ (wb_timer)
        BUF     = 020000                / a sector of the card
        NSEC    = 01000                 / 512 sectors = 256 KB
        NCHK    = 0100                  / the sectors of the comparison: 64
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
        mov     $khzmsg, r0
        jsr     pc, puts
        mov     TMR+010, r0
        jsr     pc, put16

        mov     $w1msg, wlab            / 1. one line
        jsr     pc, rows
        mov     $DIVC, r0
        jsr     pc, setphy
        jsr     pc, sumsecs
        mov     csum, sum1
        jsr     pc, set4                / 2. four lines
        jsr     pc, sumsecs
        mov     csum, sum4
        mov     $s1msg, r0
        jsr     pc, puts
        mov     sum1, r0
        jsr     pc, put16
        mov     $s4msg, r0
        jsr     pc, puts
        mov     sum4, r0
        jsr     pc, put16
        mov     $samemsg, r0
        cmp     sum1, sum4
        beq     1f
        mov     $diffmsg, r0
1:      jsr     pc, puts
        mov     $w4msg, wlab            / 3. the speed with four lines
        jsr     pc, rows
        mov     $endmsg, r0
        jsr     pc, puts
halt1:  br      halt1

/ rows: the speed at each divider of the table, the label of the rows is wlab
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
        mov     $NSEC, secn
        mov     TMR, tstart             / CLK_L first: it latches CLK_H
        mov     TMR+2, tstart+2
        mov     TMR+4, bstart
        mov     TMR+6, bstart+2
3:      mov     $BUF, r0
        jsr     pc, readsec
        bcc     4f
        jsr     pc, dbg
        jmp     fail
4:      inc     lbal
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

/ sumsecs: csum = a checksum (rotate left, add the word) of the first NCHK sectors
sumsecs:clr     csum
        clr     lbal
        clr     lbah
        mov     $NCHK, secn
1:      mov     $BUF, r0
        jsr     pc, readsec
        bcc     2f
        jsr     pc, dbg
        jmp     fail
2:      mov     $BUF, r4
        mov     $256, r5
3:      asl     csum
        adc     csum
        add     (r4)+, csum
        dec     r5
        bne     3b
        inc     lbal
        dec     secn
        bne     1b
        rts     pc

banner: .byte   015, 012
        .asciz  "SD card, 1 and 4 bits"
khzmsg: .byte   015, 012
        .asciz  "KHZ "
w1msg:  .asciz  "W1 "
w4msg:  .asciz  "W4 "
spdmsg: .asciz  "SPD "
clkmsg: .asciz  "CLK "
busmsg: .asciz  " BUS "
s1msg:  .byte   015, 012
        .asciz  "SUM1 "
s4msg:  .asciz  "SUM4 "
samemsg:.asciz  "SAME"
diffmsg:.asciz  "DIFF"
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
csum:   .word   0
sum1:   .word   0
sum4:   .word   0

        .include "sdlib.s"
