/ SPDX-License-Identifier: MIT
/ sdlib.s - the routines of the SD card programs sdtest.s and sdls.s (include it after the code of the program; docs/sdcard.md)
/
/ The registers of wb_sdio are 32 bits wide, every one takes two words: the low half at +0, the high half at +2 (a write of the high half does the write, a read of the low half
/ does the read, so low first, always). 17777400 is 0177400 for the 16 bit address of the CPU. Every command word has the ERR bit (0100000): the controller refuses commands while an
/ error is latched (the R3 reply of ACMD41 has no CRC and always latches one).
/
/ sdvec    the vectors 4 .. 0374 point to an RTI
/ setphy   r0 = the divider of the SD clock (the clock is about the system clock / (2 * r0), at least 2), push-pull CMD and DAT, blocks of 512 bytes
/ set4     ACMD6 and the width field of the PHY register: the bus is 4 bits wide (wb_sdio with NUMIO = 4, the QA7 target vm2_ddr3_sd4); stops with "FAIL" on an error
/ sdinit   CMD0, CMD8, ACMD41 .. CMD7: the card is selected; prints the CID, the RCA and the OCR; stops with "FAIL" on an error
/ readmulti  mcnt sectors from lbal:lbah to r0 with CMD18 (two FIFOs alternate, the clock must stop between the blocks: shdn = 0100000 before setphy), CMD12 at the end; C is set on an error
/ readsec  the sector lbal:lbah (a 32 bit number) into the 512 bytes at r0, in the order of the card (byte 0 is the low byte of the first word); C is set on an error
/ cmd, dbg, fail, puts, crlf, put16, put8, putc, putdec

        XCSR    = 0177564
        XBUF    = 0177566
        SD      = 0177400
        CMDR    = SD + 0                / CMD, the command word and its status
        ARGR    = SD + 4                / ARG, the argument and the reply
        FIFOA   = SD + 010
        PHYR    = SD + 020

        ERR     = 0100000
        CMDB    = 0100
        R1      = 0400
        R2      = 01000
        R1B     = 01400
        MEMB    = 04000
        BUSYL   = 064000                / CMDBUSY, DMA, MEM in the low half of CMD
        BUSYH   = 020                   / CARDBUSY in the high half

sdvec:  mov     $4, r1
1:      mov     $trap, (r1)+
        mov     $0340, (r1)+
        cmp     r1, $0400
        bne     1b
        rts     pc

setphy: mov     r0, curn
        bis     $030000, r0             / push-pull CMD and DAT
        bis     wdt, r0                 / the bus width: 0 - 1 bit, 02000 - 4 bits (set4)
        bis     shdn, r0                / the clock stops between the blocks: 0100000 for readmulti, else 0
        mov     r0, *$PHYR
        mov     $04400, *$PHYR+2        / 512 byte blocks (0x0900)
        rts     pc

/ set4: the card must be selected (after sdinit); the divider stays
set4:   mov     $071, stage
        mov     $ERR+CMDB+R1+067, r0    / CMD55 with the RCA
        clr     r1
        mov     rca, r2
        jsr     pc, cmd
        bit     $ERR, r4
        beq     1f
        jmp     fail
1:      mov     $ERR+CMDB+R1+6, r0      / ACMD6, the argument 2: 4 bits
        mov     $2, r1
        clr     r2
        jsr     pc, cmd
        bit     $ERR, r4
        beq     2f
        jmp     fail
2:      mov     $02000, wdt             / 0x0400 in the PHY register: the bus width 4
        mov     curn, r0
        jmp     setphy

sdinit: mov     $060, stage
        mov     $ERR+CMDB, r0           / CMD0
        clr     r1
        clr     r2
        jsr     pc, cmd
        bit     $ERR, r4
        beq     2f
        jmp     fail
2:      mov     $070, stage
        mov     $ERR+CMDB+R1+010, r0    / CMD8, the voltage and the check pattern; an old card or an MMC does not answer
        mov     $0652, r1               / 0x1AA
        clr     r2
        jsr     pc, cmd
        mov     $0377, hcsh             / the high half of the ACMD41 argument: the voltage window
        bit     $ERR, r4
        bne     7f
        mov     $040377, hcsh           / CMD8 was answered (an SD 2.0 card): HCS, bit 30, so that a high capacity card (SDHC, SDXC) leaves the busy state
7:
        mov     $0101, stage
        mov     $01750, tries
3:      mov     $ERR+CMDB+R1+067, r0    / CMD55 (APP_CMD), RCA 0
        clr     r1
        clr     r2
        jsr     pc, cmd
        mov     $ERR+CMDB+R1+051, r0    / ACMD41: the OCR is 0xFF8000 (2.7 .. 3.6 V), HCS only if CMD8 was answered (a card of 2 GB or less ignores it)
        mov     $0100000, r1
        mov     hcsh, r2
        jsr     pc, cmd
        tst     r2                      / bit 31 of the reply: the card is ready
        blt     4f
        dec     tries
        bne     3b
        jmp     fail
4:      mov     r1, ocrl
        mov     r2, ocrh

        mov     $062, stage
        mov     $ERR+CMDB+R2+2, r0      / CMD2, the CID goes to FIFOA
        clr     r1
        clr     r2
        jsr     pc, cmd
        bit     $ERR, r4
        beq     5f
        jmp     fail
5:      mov     $cidmsg, r0
        jsr     pc, puts
        mov     $4, r5
6:      mov     *$FIFOA, r1             / low half first
        mov     *$FIFOA+2, r0
        jsr     pc, put16               / high half
        mov     r1, r0
        jsr     pc, put16
        dec     r5
        bne     6b
        jsr     pc, crlf

        mov     $063, stage
        mov     $ERR+CMDB+R1+3, r0      / CMD3, the card answers its RCA in the high half
        clr     r1
        clr     r2
        jsr     pc, cmd
        bit     $ERR, r4
        beq     7f
        jmp     fail
7:      mov     r2, rca
        mov     $rcamsg, r0
        jsr     pc, puts
        mov     r2, r0
        jsr     pc, put16
        mov     $ocrmsg, r0
        jsr     pc, puts
        mov     ocrh, r0
        jsr     pc, put16
        mov     ocrl, r0
        jsr     pc, put16
        jsr     pc, crlf

        mov     $067, stage
        mov     $ERR+CMDB+R1B+7, r0     / CMD7, select the card
        clr     r1
        mov     rca, r2
        jsr     pc, cmd
        bit     $ERR, r4
        beq     8f
        jmp     fail
8:      rts     pc

readsec:mov     r0, dst
        mov     lbal, r1                / a card of 2 GB or less is addressed by bytes: the sector * 512
        mov     lbah, r2
        bit     $040000, ocrh           / CCS (bit 30 of the OCR): a block addressed card
        bne     2f
        mov     $011, r3
1:      asl     r1
        rol     r2
        dec     r3
        bne     1b
2:      mov     $0122, stage
        mov     $ERR+CMDB+R1+MEMB+021, r0       / CMD17
        jsr     pc, cmd
        bit     $ERR, r4
        bne     4f
        bit     $0100, r5               / RXERR: a transfer error
        bne     4f
        mov     dst, r3
        mov     $0200, r5
3:      mov     *$FIFOA, r1             / low half first
        mov     *$FIFOA+2, r0
        swab    r0                      / the card sends the first byte first: it is the low byte of a word of the PDP-11
        swab    r1
        mov     r0, (r3)+
        mov     r1, (r3)+
        dec     r5
        bne     3b
        clc
        rts     pc
4:      sec
        rts     pc

/ wbusy: waits while the controller is busy; r4:r5 = the status of CMD (low, high), ERR is set in r4 after a timeout; clobbers r0, r3
wbusy:  mov     $040, r3
0:      clr     r0
1:      mov     *$CMDR, r4              / low half first
        mov     *$CMDR+2, r5
        bit     $BUSYL, r4
        bne     2f
        bit     $BUSYH, r5
        beq     3f
2:      dec     r0
        bne     1b
        dec     r3
        bne     0b
        inc     tmo
        bis     $ERR, r4
3:      rts     pc

/ readmulti: r0 = the destination, lbal:lbah = the first sector, mcnt = the number of sectors (1 or more) as one CMD18 read: block s is in FIFOA (s even) or FIFOB (s odd); the next block is requested
/ (a command without CMD, MEM and the FIFO of the block after) before the one that has arrived is copied out, the CMD12 goes out before the last block is copied. The clock must stop between the blocks:
/ the PHY register needs shdn (SDIOCK_SHUTDN, bit 15) when it is written by setphy. C is set on an error.
readmulti:
        mov     r0, dst
        mov     lbal, r1
        mov     lbah, r2
        bit     $040000, ocrh           / a block addressed card
        bne     2f
        mov     $011, r3
1:      asl     r1
        rol     r2
        dec     r3
        bne     1b
2:      mov     r1, *$ARGR
        mov     r2, *$ARGR+2
        mov     $0122, stage
        mov     $ERR+CMDB+R1+MEMB+022, r0       / CMD18
        mov     r0, *$CMDR
        clr     *$CMDR+2
        clr     ms
mloop:  jsr     pc, wbusy               / the block ms has arrived
        bit     $ERR, r4
        bne     merr
        bit     $0100, r5               / RXERR
        bne     merr
        mov     ms, r0
        inc     r0
        cmp     r0, mcnt
        bhis    mlast
        mov     $MEMB, r0               / the next block into the other FIFO: FIFOB after an even block
        bit     $1, ms
        bne     3f
        bis     $010000, r0
3:      mov     r0, *$CMDR
        clr     *$CMDR+2
        br      mcopy
mlast:  clr     *$ARGR                  / CMD12
        clr     *$ARGR+2
        mov     $ERR+CMDB+R1B+014, r0
        mov     r0, *$CMDR
        clr     *$CMDR+2
mcopy:  mov     $FIFOA, r1              / the FIFO of this block
        bit     $1, ms
        beq     4f
        mov     $FIFOA+4, r1
4:      mov     dst, r3
        mov     $0200, r5
5:      mov     (r1), r4                / low half first (the register of the FIFO, read twice: low, high)
        mov     2(r1), r0
        swab    r0
        swab    r4
        mov     r0, (r3)+
        mov     r4, (r3)+
        dec     r5
        bne     5b
        mov     r3, dst
        inc     ms
        cmp     ms, mcnt
        blo     mloop
        jsr     pc, wbusy               / the CMD12 is done
        bit     $ERR, r4
        bne     merr
        clc
        rts     pc
merr:   sec
        rts     pc

/ cmd: r0 = command word, r1:r2 = argument (low, high); returns r4:r5 = status of CMD (low, high), r1:r2 = the reply (ARG). Clobbers r0, r3.
cmd:    mov     r1, *$ARGR
        mov     r2, *$ARGR+2
        mov     r0, *$CMDR
        clr     *$CMDR+2
        clr     tmo
        mov     $040, r3                / 32 * 65536 polls
0:      clr     r0
1:      mov     *$CMDR, r4              / low half first
        mov     *$CMDR+2, r5
        bit     $BUSYL, r4
        bne     2f
        bit     $BUSYH, r5
        beq     3f
2:      dec     r0
        bne     1b
        dec     r3
        bne     0b
        inc     tmo                     / a timeout: the last status is kept, ERR is set in r4 for the callers
        bis     $ERR, r4
3:      mov     *$ARGR, r1
        mov     *$ARGR+2, r2
        rts     pc

/ dbg: the stage, the status of the last command (high, low half) and its reply (high, low half), and T after a timeout
dbg:    mov     r0, -(sp)
        mov     r3, -(sp)
        jsr     pc, crlf
        mov     stage, r3
        jsr     pc, putc
        mov     $040, r3
        jsr     pc, putc
        mov     r5, r0
        jsr     pc, put16
        mov     r4, r0
        jsr     pc, put16
        mov     r2, r0
        jsr     pc, put16
        mov     r1, r0
        jsr     pc, put16
        tst     tmo
        beq     1f
        mov     $0124, r3               / T
        jsr     pc, putc
1:      mov     (sp)+, r3
        mov     (sp)+, r0
        rts     pc

/ fail: "FAIL", then dbg, then it stops
fail:   mov     $failmsg, r0
        jsr     pc, puts
        jsr     pc, dbg
        jsr     pc, crlf
halt2:  br      halt2

/ puts: r0 = address of a string that ends with 0; clobbers r0, r3
puts:   movb    (r0)+, r3
        beq     1f
        jsr     pc, putc
        br      puts
1:      rts     pc

crlf:   mov     $015, r3
        jsr     pc, putc
        mov     $012, r3
        jmp     putc

/ put16: r0 = the word, printed as 4 hexadecimal digits and a space; keeps all registers but r3
put16:  mov     r1, -(sp)
        mov     r2, -(sp)
        mov     r0, r1
        mov     $4, r2
1:      clr     r3
        asl     r1
        rol     r3
        asl     r1
        rol     r3
        asl     r1
        rol     r3
        asl     r1
        rol     r3
        cmp     r3, $011
        ble     2f
        add     $7, r3
2:      add     $060, r3
        jsr     pc, putc
        dec     r2
        bne     1b
        mov     $040, r3
        jsr     pc, putc
        mov     (sp)+, r2
        mov     (sp)+, r1
        rts     pc

/ put8: r0 = a byte (the low 8 bits), printed as 2 hexadecimal digits and a space; keeps all registers but r3
put8:   mov     r1, -(sp)
        mov     r2, -(sp)
        mov     r0, r1
        bic     $0177400, r1
        swab    r1                      / the byte in the upper half: the nibbles come out of the top
        mov     $2, r2
1:      clr     r3
        asl     r1
        rol     r3
        asl     r1
        rol     r3
        asl     r1
        rol     r3
        asl     r1
        rol     r3
        cmp     r3, $011
        ble     2f
        add     $7, r3
2:      add     $060, r3
        jsr     pc, putc
        dec     r2
        bne     1b
        mov     $040, r3
        jsr     pc, putc
        mov     (sp)+, r2
        mov     (sp)+, r1
        rts     pc

/ putdec: r2:r1 = a 32 bit number (high, low), printed in decimal without leading zeros; keeps r4, r5, clobbers r0 .. r3
putdec: mov     r4, -(sp)
        mov     r5, -(sp)
        mov     $pow10, r4
        clr     r5                      / 1 after the first digit
1:      clr     r0
2:      cmp     r2, (r4)                / the number >= the power of ten?
        blo     4f
        bhi     3f
        cmp     r1, 2(r4)
        blo     4f
3:      sub     2(r4), r1
        sbc     r2
        sub     (r4), r2
        inc     r0
        br      2b
4:      tst     r0
        bne     5f
        tst     r5
        bne     5f
        cmp     r4, $pow10end-4         / the last digit is always printed
        bne     6f
5:      add     $060, r0
        mov     r0, r3
        jsr     pc, putc
        mov     $1, r5
6:      add     $4, r4
        cmp     r4, $pow10end
        blo     1b
        mov     (sp)+, r5
        mov     (sp)+, r4
        rts     pc

putc:   tstb    *$XCSR
        bpl     putc
        movb    r3, *$XBUF
        rts     pc

trap:   rti

pow10:
        .word   035632, 0145000
        .word   02765, 0160400
        .word   0230, 0113200
        .word   017, 041100
        .word   01, 0103240
        .word   00, 023420
        .word   00, 01750
        .word   00, 0144
        .word   00, 012
        .word   00, 01
pow10end:
stage:  .word   0
tries:  .word   0
hcsh:   .word   0
ocrl:   .word   0
ocrh:   .word   0
rca:    .word   0
tmo:    .word   0
curn:   .word   0
wdt:    .word   0
shdn:   .word   0
ms:     .word   0
mcnt:   .word   0
lbal:   .word   0
lbah:   .word   0
dst:    .word   0
cidmsg: .byte   015, 012
        .asciz  "CID "
rcamsg: .asciz  "RCA "
ocrmsg: .asciz  " OCR "
failmsg:.byte   015, 012
        .asciz  "FAIL "
        .even
