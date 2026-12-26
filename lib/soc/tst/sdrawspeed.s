/ SPDX-License-Identifier: MIT
/ sdrawspeed - the speed of the SD card on any card (no file system needed), measured with the counters wb_timer: for each divider of the table `speeds` the first NSEC sectors (512 bytes) of the card are read
/ one by one (CMD17) and thrown away; "SPD <divider> CLK <hi> <lo> BUS <hi> <lo>" is the time in clock cycles and the bus cycles of the CPU. KHZ is the clock of the counters in kHz.
/ Loaded from a tape by the boot ROM, start address 01000.

        TMR     = 0177500               / CLK_L, CLK_H, BUS_L, BUS_H, KHZ (wb_timer)
        BUF     = 020000                / a sector of the card
        NSEC    = 01000                 / 512 sectors = 256 KB

        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        .ifndef PHYINIT
        PHYINIT = 0374
        .endif
        mov     $PHYINIT, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        mov     $khzmsg, r0
        jsr     pc, puts
        mov     TMR+010, r0
        jsr     pc, put16

        mov     $speeds, spp
2:      mov     *spp, r0                / 0 ends the table
        beq     5f
        jsr     pc, setphy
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
        jsr     pc, crlf
        add     $2, spp
        br      2b

5:      mov     $endmsg, r0
        jsr     pc, puts
halt1:  br      halt1

banner: .byte   015, 012
        .asciz  "SD card, raw read speed"
khzmsg: .byte   015, 012
        .asciz  "KHZ "
spdmsg: .byte   015, 012
        .asciz  "SPD "
clkmsg: .asciz  "CLK "
busmsg: .asciz  " BUS "
endmsg: .byte   015, 012
        .asciz  "END"
        .byte   015, 012, 0
        .even
        .ifdef  NANO
speeds: .word   1, 2, 3, 4, 6, 010, 0           / the divider counts system clocks of 22.5 .. 49.5 MHz: SD clock = clock / (4 x divider)
        .else
speeds: .word   2, 3, 4, 6, 010, 014, 020, 0
        .endif
spp:    .word   0
tstart: .word   0, 0
bstart: .word   0, 0
secn:   .word   0

        .include "sdlib.s"
