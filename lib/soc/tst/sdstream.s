/ SPDX-License-Identifier: MIT
/ sdstream - the CMD18 stream of the handler SD.SYS (rt11/SD.MAC, SDMGO / SDMEV) at the level of the registers, polled: for the stream lengths of the table `ctab` (sectors per CMD18)
/ the first NSEC sectors are read; one INT of the controller (CSR bit 7, IE = 0) is awaited and cleared for each block that arrives, the next block is requested into the other FIFO
/ (a command with MEMB, plus bit 12 for FIFOB) and the arrived one is copied out of FIFOAS or FIFOBS (registers 10 and 11 of wb_sdio with BSWAP = 1, the words of the PDP-11 in memory
/ order); CMD12 goes out before the last block is copied, and its INT ends the stream. The PHY register has the clock shutdown bit (0100000) during the streams.
/ Prints "N <sectors> PER <sectors per stream> EV <INT events of the last stream> CLK <hi> <lo>" (the clocks of CLK of wb_timer for NSEC sectors; KHZ is the clock in kHz), then
/ "CHK <n>": the first 16 sectors by one stream and by 16 CMD17 (readsec) compared (0000 = identical, else the number of the first word that differs plus 1).
/ A stream that fails prints "FAIL" and the stage with the status (dbg of sdlib.s). Reads only. Loaded from a tape by the boot ROM, start address 01000.

        TMR     = 0177500               / CLK_L, CLK_H, BUS_L, BUS_H, KHZ (wb_timer)
        CSR     = 0177474               / bit 7 INT (write 1 clears), bit 6 IE
        BUF     = 020000                / the sectors of the stream (16 sectors = 8 KB)
        BUF2    = 040000                / the same sectors, one by one
        FIFOAS  = SD + 050              / register 10: FIFOA with the byte order of the PDP-11
        FIFOBS  = SD + 054              / register 11: FIFOB with the byte order of the PDP-11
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
        bit     $040000, ocrh           / a block addressed card only
        bne     1f
        jmp     fail
1:      mov     $khzmsg, r0
        jsr     pc, puts
        mov     TMR+010, r0
        jsr     pc, put16
        mov     $0100000, shdn          / the clock stops between the blocks
        mov     $2, r0
        jsr     pc, setphy
        mov     $ctab, cpp
2:      mov     *cpp, r0                / 0 ends the table
        bne     11f
        jmp     5f
11:     mov     r0, scnt
        add     $2, cpp
        clr     tsum
        clr     tsum+2
        clr     lbal
        clr     lbah
        mov     $NSEC, secn
3:      mov     $BUF, sdst
        mov     TMR, r0                 / CLK_L first: it latches CLK_H
        mov     TMR+2, r1
        mov     r0, ta
        mov     r1, ta+2
        jsr     pc, strm
        bcc     4f
        jmp     fail
4:      mov     TMR, r0
        mov     TMR+2, r1
        sub     ta, r0
        sbc     r1
        sub     ta+2, r1
        add     r0, tsum
        adc     tsum+2
        add     r1, tsum+2
        add     scnt, lbal
        adc     lbah
        sub     scnt, secn
        bne     3b
        mov     $nmsg, r0
        jsr     pc, puts
        mov     $NSEC, r0
        jsr     pc, put16
        mov     $permsg, r0
        jsr     pc, puts
        mov     scnt, r0
        jsr     pc, put16
        mov     $evmsg, r0
        jsr     pc, puts
        mov     nev, r0
        jsr     pc, put16
        mov     $clkmsg, r0
        jsr     pc, puts
        mov     tsum+2, r0
        jsr     pc, put16
        mov     tsum, r0
        jsr     pc, put16
        jsr     pc, crlf
        jmp     2b

/ the data check: 16 sectors by one stream, then one by one
5:      mov     $16, scnt
        clr     lbal
        clr     lbah
        mov     $BUF, sdst
        jsr     pc, strm
        bcc     6f
        jmp     fail
6:      clr     shdn
        mov     $2, r0
        jsr     pc, setphy
        mov     $BUF2, dst2
        mov     $16, secn
7:      mov     dst2, r0
        jsr     pc, readsec
        bcc     12f
        jmp     fail
12:     add     $01000, dst2
        inc     lbal
        dec     secn
        bne     7b
        mov     $BUF, r0
        mov     $BUF2, r1
        mov     $010000, r2             / 4096 words
        clr     r3                      / the number of the first word that differs plus 1, 0 if none
9:      cmp     (r0)+, (r1)+
        beq     10f
        tst     r3
        bne     10f
        mov     $010000, r3
        sub     r2, r3
        inc     r3
10:     dec     r2
        bne     9b
        mov     $chkmsg, r0
        jsr     pc, puts
        mov     r3, r0
        jsr     pc, put16
        mov     $endmsg, r0
        jsr     pc, puts
halt1:  br      halt1

/ wint: wait for the INT of the controller, clear it (IE stays 0), read the status of CMD into r4 (low) and r5 (high); C is set after a timeout or an error (ERR, RXERR)
wint:   mov     $040, r3
1:      clr     r0
2:      bit     $0200, *$CSR
        bne     3f
        dec     r0
        bne     2b
        dec     r3
        bne     1b
        mov     $0777, stage            / a timeout: no interrupt
        mov     *$CMDR, r4
        mov     *$CMDR+2, r5
        sec
        rts     pc
3:      mov     $0200, *$CSR
        mov     *$CMDR, r4              / low half first
        mov     *$CMDR+2, r5
        inc     nev
        bit     $ERR, r4
        bne     4f
        bit     $0100, r5
        bne     4f
        clc
        rts     pc
4:      sec
        rts     pc

/ strm: scnt sectors from lbal:lbah to sdst (a block addressed card), one CMD18; C is set on an error. The events are counted in nev.
strm:   clr     nev
        mov     $0200, *$CSR            / INT clear, IE = 0
        mov     $ERR+0200, *$CMDR       / the FIFO pointers to 0
        clr     *$CMDR+2
        mov     lbal, *$ARGR
        mov     lbah, *$ARGR+2
        mov     $0122, stage
        mov     $ERR+CMDB+R1+MEMB+022, r0       / CMD18
        mov     r0, *$CMDR
        clr     *$CMDR+2
        clr     sbi
sl:     jsr     pc, wint                / the block sbi has arrived
        bcc     1f
        jmp     fail
1:      mov     sbi, r0
        inc     r0
        cmp     r0, scnt
        bhis    slast
        mov     $MEMB, r0               / the next block into the other FIFO: FIFOB after an even block
        bit     $1, sbi
        bne     3f
        bis     $010000, r0
3:      mov     r0, *$CMDR
        clr     *$CMDR+2
        br      scopy
slast:  clr     *$ARGR                  / CMD12 before the last block is copied
        clr     *$ARGR+2
        mov     $ERR+CMDB+R1B+014, r0
        mov     r0, *$CMDR
        clr     *$CMDR+2
scopy:  mov     $FIFOAS, r0
        bit     $1, sbi
        beq     4f
        mov     $FIFOBS, r0
4:      mov     r0, r1
        add     $2, r1
        mov     sdst, r3
        mov     $0100, r5
5:      mov     (r0), (r3)+             / low half first: the first word
        mov     (r1), (r3)+
        mov     (r0), (r3)+
        mov     (r1), (r3)+
        dec     r5
        bne     5b
        mov     r3, sdst
        inc     sbi
        cmp     sbi, scnt
        blo     sl
        mov     $0123, stage
        jsr     pc, wint                / the CMD12 is done
        bcc     6f
        jmp     fail
6:      rts     pc

banner: .byte   015, 012
        .asciz  "SD card, CMD18 streams, polled INT per block"
khzmsg: .byte   015, 012
        .asciz  "KHZ "
chkmsg: .byte   015, 012
        .asciz  "CHK "
nmsg:   .byte   015, 012
        .asciz  "N "
permsg: .asciz  " PER "
evmsg:  .asciz  " EV "
clkmsg: .asciz  " CLK "
endmsg: .byte   015, 012
        .asciz  "END"
        .byte   015, 012, 0
        .even
ctab:   .word   16, 4, 2, 0           / sectors per stream
cpp:    .word   0
scnt:   .word   0
sbi:    .word   0
nev:    .word   0
sdst:   .word   0
dst2:   .word   0
ta:     .word   0, 0
tsum:   .word   0, 0
secn:   .word   0

        .include "sdlib.s"
