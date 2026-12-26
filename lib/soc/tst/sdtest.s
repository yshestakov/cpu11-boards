/ SPDX-License-Identifier: MIT
/ sdtest - reads block 0 of the SD card on the DE0 (wb_sdio, docs/sdcard.md) and prints all of its 512 bytes on the console; loaded from a tape by the boot ROM, start address 01000.
/ It is read-only: nothing is written to the card. The routines are in sdlib.s (the sequence CMD0, CMD8, CMD55 + ACMD41, CMD2, CMD3, CMD7, CMD17).
/
/ Console output: a banner, "CID" with its four 32 bit words, "RCA", the OCR (bit 31 ready, bit 30 high capacity), the 512 bytes of the block as 8 words of 2 bytes per line
/ (the first byte of a word is the one that comes first from the card, as in a hex dump), the last word of the block (a boot signature is 55AA) and "OK", or "FAIL <stage> <status ..>".
/ The clock stays at the default of the controller (the divider 0xFC: 100 kHz on a 100 MHz clock).

        BUF     = 020000                / the 512 bytes of the block

        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        .ifndef PHYINIT
        PHYINIT = 0374
        .endif
        mov     $PHYINIT, r0            / the default clock of the controller (0374; sdnano.s sets another divider for a slower system clock)
        jsr     pc, setphy
        jsr     pc, sdinit

        clr     lbal
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     1f
        jsr     pc, dbg
        jmp     fail
1:      mov     $blkmsg, r0
        jsr     pc, puts
        mov     $BUF, r4                / the pointer (put16 and crlf clobber r3, not r1, r4, r5)
        mov     $040, r1                / 32 lines of 8 words = the 512 bytes
2:      jsr     pc, crlf
        mov     $010, r5
3:      mov     (r4)+, r0
        swab    r0                      / the byte that comes first from the card is the high digit
        jsr     pc, put16
        dec     r5
        bne     3b
        dec     r1
        bne     2b
        jsr     pc, crlf
        mov     $lastmsg, r0
        jsr     pc, puts
        mov     BUF+0776, r0
        swab    r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $okmsg, r0
        jsr     pc, puts
halt1:  br      halt1

banner: .byte   015, 012
        .asciz  "SD card, block 0"
blkmsg: .asciz  "BLK0"
lastmsg:.asciz  "LAST "
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
        .even

        .include "sdlib.s"
