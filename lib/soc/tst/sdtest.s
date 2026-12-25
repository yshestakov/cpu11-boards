/ sdtest - reads block 0 of the SD card on the DE0 (wb_sdio, docs/sdcard.md) and prints it on the console; loaded from a tape by the boot ROM, start address 01000.
/ It is read-only: nothing is written to the card.
/
/ The registers of wb_sdio are 32 bits wide, every one takes two words: the low half at +0, the high half at +2 (a write of the high half does the write, a read of the low half
/ does the read, so low first, always). 17777400 is 0177400 for the 16 bit address of the CPU.
/
/ The sequence of an SD card of 2 GB or less (the card of the DE0 is a 16 MB one):  CMD0, CMD8 (an old card answers an error: ignored), CMD55 + ACMD41 until the card is
/ ready, CMD2 (the CID is in FIFOA), CMD3 (the RCA), CMD7 (select), CMD17 block 0 (the 512 bytes are in FIFOA, a 32 bit word at a time, the first byte in bits 31:24).
/ Every command word has the ERR bit (0100000): the controller refuses commands while an error is latched (the R3 reply of ACMD41 has no CRC and always latches one).
/
/ Console output: a banner, "CID" with its four 32 bit words, "RCA", the OCR (bit 31 ready, bit 30 high capacity), all 512 bytes of the block as 16 bit words, 8 per line (the first
/ byte is the high byte of the first word), the last word of the block (the boot signature 055 0252 is 055252 in a block that has one), and "OK" or "FAIL <stage> <status>".
/ The clock stays at the default of the controller (100 kHz on a 100 MHz clock), push-pull drive of CMD and DAT is switched on.

        XCSR    = 0177564
        XBUF    = 0177566
        SD      = 0177400
        CMDR    = SD + 0                / CMD, the command word and its status
        ARGR    = SD + 4                / ARG, the argument and the reply
        FIFOA   = SD + 010
        PHYR    = SD + 020
        BUF     = 020000                / the 512 bytes of the block

        ERR     = 0100000
        CMDB    = 0100
        R1      = 0400
        R2      = 01000
        R1B     = 01400
        MEMB    = 04000
        BUSYL   = 064000                / CMDBUSY, DMA, MEM in the low half of CMD
        BUSYH   = 020                   / CARDBUSY in the high half

        .text
        . = 01000
start:  mov     $01000, sp
        mov     $4, r1                  / every vector: PC = rti, PSW = 0340
1:      mov     $trap, (r1)+
        mov     $0340, (r1)+
        cmp     r1, $0400
        bne     1b

        mov     $banner, r0
        jsr     pc, puts

        mov     $030374, *$PHYR         / PHY: push-pull CMD and DAT (0x3000), clock divider 0xFC
        mov     $04400, *$PHYR+2        / 512 byte blocks (0x0900)

        mov     $060, stage
        mov     $ERR+CMDB, r0           / CMD0
        clr     r1
        clr     r2
        jsr     pc, cmd
        bit     $ERR, r4
        beq     2f
        jmp     fail
2:
        mov     $070, stage
        mov     $ERR+CMDB+R1+010, r0    / CMD8, the voltage and the check pattern; an old card or an MMC does not answer
        mov     $0652, r1               / 0x1AA
        clr     r2
        jsr     pc, cmd

        mov     $0101, stage
        mov     $01750, tries
3:      mov     $ERR+CMDB+R1+067, r0    / CMD55 (APP_CMD), RCA 0
        clr     r1
        clr     r2
        jsr     pc, cmd
        mov     $ERR+CMDB+R1+051, r0    / ACMD41: the OCR is 0xFF8000 (2.7 .. 3.6 V), no HCS (cards of 2 GB or less)
        mov     $0100000, r1
        mov     $0377, r2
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
        jsr     pc, dbg
        bit     $ERR, r4
        beq     8f
        jmp     fail

8:      mov     $0122, stage
        mov     $ERR+CMDB+R1+MEMB+021, r0       / CMD17, block 0 (the byte address 0)
        clr     r1
        clr     r2
        jsr     pc, cmd
        jsr     pc, dbg
        bit     $ERR, r4
        beq     9f
        jmp     fail
9:      bit     $0100, r5               / RXERR: a transfer error
        beq     10f
        jmp     fail
10:     mov     $BUF, r3
        mov     $0200, r5
11:     mov     *$FIFOA, r1             / low half first
        mov     *$FIFOA+2, r0
        mov     r0, (r3)+               / the high half is the first two bytes
        mov     r1, (r3)+
        dec     r5
        bne     11b

        mov     $blkmsg, r0
        jsr     pc, puts
        mov     $BUF, r4                / the pointer (put16 and crlf clobber r3, not r1, r4, r5)
        mov     $040, r1                / 32 lines of 8 words = the 512 bytes
13:     jsr     pc, crlf
        mov     $010, r5
12:     mov     (r4)+, r0
        jsr     pc, put16
        dec     r5
        bne     12b
        dec     r1
        bne     13b
        jsr     pc, crlf
        mov     $lastmsg, r0
        jsr     pc, puts
        mov     BUF+0776, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $okmsg, r0
        jsr     pc, puts
halt1:  br      halt1

/ cmd: r0 = command word, r1:r2 = argument (low, high); returns r4:r5 = status of CMD (low, high), r1:r2 = the reply (ARG). Clobbers r0.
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
        mov     $015, r3
        jsr     pc, putc
        mov     $012, r3
        jsr     pc, putc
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

/ put16: r0 = the word, printed as 4 hexadecimal digits and a space; keeps all registers but r3 (and r0)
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

putc:   tstb    *$XCSR
        bpl     putc
        movb    r3, *$XBUF
        rts     pc

trap:   rti

stage:  .word   0
tries:  .word   0
ocrl:   .word   0
ocrh:   .word   0
rca:    .word   0
tmo:    .word   0
banner: .byte   015, 012
        .asciz  "SD card, block 0"
cidmsg: .byte   015, 012
        .asciz  "CID "
rcamsg: .asciz  "RCA "
ocrmsg: .asciz  " OCR "
blkmsg: .byte   015, 012
        .asciz  "BLK0"
lastmsg:.asciz  "LAST "
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
failmsg:.byte   015, 012
        .asciz  "FAIL "
