/ SPDX-License-Identifier: MIT
/ sdtiming - where the time of a CMD17 read goes: for each divider of the table `speeds` the first NSEC sectors (512 bytes) are read one by one (as readsec of sdlib.s does) and the
/ clock cycles (CLK of wb_timer, 17777500) are counted separately for the command and the wait for the card (the call of `cmd`: ARG and CMD written, the polling of CMD up to the end of the transfer)
/ and for the drain of the FIFO (128 words of 32 bits: two reads, two SWABs, two stores of the PSRAM RAM, the loop of readsec).
/ MODE 2 reads FIFOAS like mode 1 but stores nothing (TST), so mode 1 minus mode 2 is the cost of the stores into the PSRAM.
/ MODE 0 drains FIFOA as readsec of sdlib.s does (SWAB), MODE 1 drains FIFOAS (register 10 of wb_sdio with BSWAP = 1: the words of the PDP-11 in memory order, no SWAB, two words per pass of an
/ unrolled loop). The last line, "CHK", compares one sector read in both ways (0000 = the same).
/ Prints "DIV <divider> MODE <m> N <sectors> CMD <hi> <lo> DRAIN <hi> <lo>" in clock cycles; KHZ is the clock of the counters in kHz. A sector's cmd or drain time must be below 65536 clocks.
/ Reads only. Loaded from a tape by the boot ROM, start address 01000.

        TMR     = 0177500               / CLK_L, CLK_H, BUS_L, BUS_H, KHZ (wb_timer)
        BUF     = 020000                / a sector of the card
        BUF2    = 022000                / the same sector, read the other way
        FIFOAS  = SD + 050              / register 10: FIFOA with the byte order of the PDP-11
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
        bit     $040000, ocrh           / a block addressed card only (the sector number is the argument)
        bne     1f
        jmp     fail
1:      mov     $khzmsg, r0
        jsr     pc, puts
        mov     TMR+010, r0
        jsr     pc, put16

        mov     $speeds, spp
2:      mov     *spp, r0                / 0 ends the table
        bne     11f
        jmp     5f                      / (the loop is longer than a short branch reaches)
11:
        add     $2, spp                 / spp = the mode word
        jsr     pc, setphy
        clr     tcmd
        clr     tcmd+2
        clr     tdr
        clr     tdr+2
        clr     lbal
        clr     lbah
        mov     $NSEC, secn
3:      mov     TMR, ta                 / CLK_L first: it latches CLK_H (the low 16 bits are enough for one sector)
        mov     $0122, stage
        mov     lbal, r1
        mov     lbah, r2
        mov     $ERR+CMDB+R1+MEMB+021, r0       / CMD17
        jsr     pc, cmd
        mov     TMR, tb
        bit     $ERR, r4
        bne     6f
        bit     $0100, r5               / RXERR: a transfer error
        bne     6f
        mov     $BUF, r3
        tst     *spp
        bne     7f
        mov     $0200, r5
4:      mov     *$FIFOA, r1             / low half first
        mov     *$FIFOA+2, r0
        swab    r0
        swab    r1
        mov     r0, (r3)+
        mov     r1, (r3)+
        dec     r5
        bne     4b
        br      8f
7:      mov     *spp, r0
        cmp     r0, $2
        beq     12f
        jsr     pc, aldrain
        br      8f
12:     jsr     pc, aldrain2            / MODE 2: the same reads, nothing is stored
8:
        mov     TMR, tc
        mov     tb, r0
        sub     ta, r0                  / the 16 bit differences of one sector
        add     r0, tcmd
        adc     tcmd+2
        mov     tc, r0
        sub     tb, r0
        add     r0, tdr
        adc     tdr+2
        inc     lbal
        dec     secn
        bne     3b
        mov     $divmsg, r0
        jsr     pc, puts
        mov     curn, r0
        jsr     pc, put16
        mov     $modmsg, r0
        jsr     pc, puts
        mov     *spp, r0
        jsr     pc, put16
        mov     $nmsg, r0
        jsr     pc, puts
        mov     $NSEC, r0
        jsr     pc, put16
        mov     $cmdmsg, r0
        jsr     pc, puts
        mov     tcmd+2, r0
        jsr     pc, put16
        mov     tcmd, r0
        jsr     pc, put16
        mov     $drmsg, r0
        jsr     pc, puts
        mov     tdr+2, r0
        jsr     pc, put16
        mov     tdr, r0
        jsr     pc, put16
        jsr     pc, crlf
        add     $2, spp                 / the next divider
        jmp     2b
6:      jsr     pc, dbg
        jmp     fail

/ aldrain: 128 double words of FIFOAS to (r3)+, two per pass; clobbers r0, r1, r5
aldrain:mov     $FIFOAS, r0
        mov     $FIFOAS+2, r1
        mov     $0100, r5
1:      mov     (r0), (r3)+             / low half first: the first word
        mov     (r1), (r3)+
        mov     (r0), (r3)+
        mov     (r1), (r3)+
        dec     r5
        bne     1b
        rts     pc

/ aldrain2: the same 256 reads of FIFOAS as aldrain, without the stores (TST reads the register and stores nothing): the time of the bus reads and the instructions alone
aldrain2:mov    $FIFOAS, r0
        mov     $FIFOAS+2, r1
        mov     $0100, r5
1:      tst     (r0)
        tst     (r1)
        tst     (r0)
        tst     (r1)
        dec     r5
        bne     1b
        rts     pc

/ the same sector 0 both ways: readsec (SWAB) into BUF, FIFOAS into BUF2, compared
5:      clr     lbal
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcs     6b
        mov     $0122, stage
        clr     r1
        clr     r2
        mov     $ERR+CMDB+R1+MEMB+021, r0
        jsr     pc, cmd
        bit     $ERR, r4
        bne     6b
        mov     $BUF2, r3
        jsr     pc, aldrain
        mov     $BUF, r0
        mov     $BUF2, r1
        mov     $0400, r2               / 256 words
        clr     r3                      / the number of the first word that differs plus 1, 0 if none
9:      cmp     (r0)+, (r1)+
        beq     10f
        tst     r3
        bne     10f
        mov     $0400, r3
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

banner: .byte   015, 012
        .asciz  "SD card, read timing: command and wait / FIFO drain"
khzmsg: .byte   015, 012
        .asciz  "KHZ "
divmsg: .byte   015, 012
        .asciz  "DIV "
modmsg: .asciz  " MODE "
chkmsg: .byte   015, 012
        .asciz  "CHK "
nmsg:   .asciz  " N "
cmdmsg: .asciz  " CMD "
drmsg:  .asciz  " DRAIN "
endmsg: .byte   015, 012
        .asciz  "END"
        .byte   015, 012, 0
        .even
speeds: .word   2, 0, 2, 1, 2, 2, 0          / divider, mode; the divider counts system clocks: SD clock = clock / (4 x divider) (docs/sdcard.md)
spp:    .word   0
ta:     .word   0
tb:     .word   0
tc:     .word   0
tcmd:   .word   0, 0
tdr:    .word   0, 0
secn:   .word   0

        .include "sdlib.s"
