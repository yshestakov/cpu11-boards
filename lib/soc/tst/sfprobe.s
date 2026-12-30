/ SPDX-License-Identifier: MIT
/ sfprobe - a read-only probe of the SPI flash of the Tang Nano 9K (PUYA P25Q32U, 32 Mbit) through wb_spiflash (docs/spiflash.md); loaded from a tape by the boot ROM, start address 01000.
/ wb_spiflash can only send the opcodes 9F (JEDEC ID), 05 (status) and 03 (READ): this program cannot write or erase, whatever it does.
/ Prints:
/   "ID mm tt cc"     the JEDEC ID (manufacturer, type, capacity byte: 2^cc bytes, 0x16 = 4 MB), "STA ss" the status register 1
/   "AT0 ..."         16 bytes at offset 0, read twice ("SAME" or "DIFF"); "TOP ..." 16 bytes at the last 16 bytes of the chip (capacity from the ID byte)
/   "MAP"             a sample of every 4 KB sector (the first 16 bytes): "#" = some byte is not FF, "." = all 16 bytes FF; 64 sectors a line
/   "NONFF n LAST s"  the number of sectors with data (hex) and the highest one (a Gowin bitstream at offset 0 is a hint that the chip is the configuration source)
/ A bitstream preamble (a run of FF, then 0x7E ... 0x0A?) is for the reader to judge: this program only shows the bytes.

        SF      = 0177400
        ADRL    = SF + 0
        ADRH    = SF + 2
        CTL     = SF + 4
        CNT     = SF + 6
        STA     = SF + 010
        RX      = SF + 040
        XCSR    = 0177564
        XBUF    = 0177566

        .text
        . = 01000
start:  mov     $01000, sp
        mov     $banner, r0
        jsr     pc, puts

        / JEDEC ID, 3 bytes
        mov     $idmsg, r0
        jsr     pc, puts
        clr     *$ADRL
        clr     *$ADRH
        mov     $2, *$CNT
        mov     $1, r0
        jsr     pc, doop
        mov     $3, r1
        jsr     pc, dumpb
        mov     *$RX+2, r0              / the capacity byte is byte 2: the low byte of word 1
        bic     $0177400, r0
        mov     r0, capb
        jsr     pc, crlf

        / status register 1
        mov     $stamsg, r0
        jsr     pc, puts
        clr     *$CNT
        mov     $2, r0
        jsr     pc, doop
        mov     $1, r1
        jsr     pc, dumpb
        jsr     pc, crlf

        / 16 bytes at offset 0, twice
        mov     $at0msg, r0
        jsr     pc, puts
        clr     *$ADRL
        clr     *$ADRH
        mov     $017, *$CNT
        mov     $3, r0
        jsr     pc, doop
        mov     $020, r1
        jsr     pc, dumpb
        mov     $RX, r2                 / keep the first copy
        mov     $bufa, r3
        mov     $8, r4
1:      mov     (r2)+, (r3)+
        dec     r4
        bne     1b
        clr     *$ADRL
        clr     *$ADRH
        mov     $3, r0
        jsr     pc, doop
        mov     $RX, r2
        mov     $bufa, r3
        mov     $8, r4
        mov     $samemsg, r5
2:      cmp     (r2)+, (r3)+
        beq     3f
        mov     $diffmsg, r5
3:      dec     r4
        bne     2b
        mov     r5, r0
        jsr     pc, puts
        jsr     pc, crlf

        / the last 16 bytes of the chip
        mov     capb, r1
        sub     $020, r1
        bgt     4f
        mov     $nocap, r0
        jsr     pc, puts
        jsr     pc, crlf
        br      8f
4:      cmp     r1, $010                 / 2^24 is the largest address of the 24 bit command
        ble     5f
        mov     $nocap, r0
        jsr     pc, puts
        jsr     pc, crlf
        br      8f
5:      mov     $topmsg, r0
        jsr     pc, puts
        mov     $1, r0
6:      asl     r0
        dec     r1
        bne     6b
        dec     r0                      / 2^(cap-16) - 1: the high byte of the address
        mov     r0, *$ADRH
        mov     $0177760, *$ADRL
        mov     $017, *$CNT
        mov     $3, r0
        jsr     pc, doop
        mov     $020, r1
        jsr     pc, dumpb
        jsr     pc, crlf

        / the map of the 4 KB sectors: 2^(cap-12) of them
8:      mov     $mapmsg, r0
        jsr     pc, puts
        jsr     pc, crlf
        mov     capb, r1
        sub     $014, r1
        ble     90f
        cmp     r1, $014
        bgt     90f
        mov     $1, nsec
7:      asl     nsec
        dec     r1
        bne     7b
        clr     r5                      / the sector
        clr     nff
        clr     last
        clr     col
10:     mov     r5, r0                  / ADRL = (s & 15) << 12
        bic     $0177760, r0
        swab    r0
        asl     r0
        asl     r0
        asl     r0
        asl     r0
        mov     r0, *$ADRL
        mov     r5, r0                  / ADRH = s >> 4
        asr     r0
        asr     r0
        asr     r0
        asr     r0
        mov     r0, *$ADRH
        mov     $017, *$CNT
        mov     $3, r0
        jsr     pc, doop
        mov     $RX, r2
        mov     $8, r4
        mov     $056, r3
11:     cmp     (r2)+, $0177777
        bne     12f
        dec     r4
        bne     11b
        br      13f
12:     mov     $043, r3
        inc     nff
        mov     r5, last
13:     jsr     pc, putc
        inc     col
        cmp     col, $0100
        bne     14f
        clr     col
        jsr     pc, crlf
14:     inc     r5
        cmp     r5, nsec
        blo     10b
        tst     col
        beq     15f
        jsr     pc, crlf
15:     mov     $nffmsg, r0
        jsr     pc, puts
        mov     nff, r0
        jsr     pc, put16
        mov     $lastmsg, r0
        jsr     pc, puts
        mov     last, r0
        jsr     pc, put16
        jsr     pc, crlf
        br      91f
90:     mov     $nocap, r0
        jsr     pc, puts
        jsr     pc, crlf
91:     mov     $endmsg, r0
        jsr     pc, puts
halt1:  br      halt1

/ doop: r0 = the operation (1 ID, 2 status, 3 READ), the address and the count are set; starts it and waits for DONE. Time out: "TMO", then it stops
doop:   mov     r0, *$CTL
        clr     r1
1:      bit     $2, *$STA
        bne     2f
        dec     r1
        bne     1b
        mov     $tmomsg, r0
        jsr     pc, puts
        br      halt1
2:      rts     pc

/ dumpb: r1 bytes of the receive buffer, 2 hexadecimal digits and a space each
dumpb:  mov     $RX, r2
1:      mov     (r2)+, r4
        mov     r4, r0
        jsr     pc, put8
        dec     r1
        ble     9f
        swab    r4
        mov     r4, r0
        jsr     pc, put8
        dec     r1
        bgt     1b
9:      rts     pc

/ put8: r0 = a byte (the low 8 bits), two hexadecimal digits and a space; keeps all registers but r3
put8:   mov     r0, r3
        asr     r3
        asr     r3
        asr     r3
        asr     r3
        bic     $0177760, r3
        jsr     pc, hexd
        mov     r0, r3
        bic     $0177760, r3
        jsr     pc, hexd
        mov     $040, r3
        jmp     putc

/ put16: r0 = a word, 4 hexadecimal digits and a space; keeps all registers but r3
put16:  mov     r0, -(sp)
        swab    r0
        jsr     pc, put8
        mov     (sp), r0
        jsr     pc, put8
        mov     (sp)+, r0
        rts     pc

hexd:   cmp     r3, $011
        ble     1f
        add     $7, r3
1:      add     $060, r3
        jmp     putc

puts:   movb    (r0)+, r3
        beq     1f
        jsr     pc, putc
        br      puts
1:      rts     pc

crlf:   mov     $015, r3
        jsr     pc, putc
        mov     $012, r3
putc:   tstb    *$XCSR
        bpl     putc
        movb    r3, *$XBUF
        rts     pc

banner: .byte   015, 012
        .asciz  "SFPROBE (read only)"
        .byte   015, 012, 0
idmsg:  .asciz  "ID "
stamsg: .asciz  "STA "
at0msg: .asciz  "AT0 "
topmsg: .asciz  "TOP "
mapmsg: .asciz  "MAP (4 KB sectors, the first 16 bytes: # data, . all FF)"
nffmsg: .asciz  "NONFF "
lastmsg:.asciz  "LAST "
samemsg:.asciz  "SAME"
diffmsg:.asciz  "DIFF"
nocap:  .asciz  "CAP?"
tmomsg: .byte   015, 012
        .asciz  "TMO"
endmsg: .byte   015, 012
        .asciz  "END"
        .even
capb:   .word   0
nsec:   .word   0
nff:    .word   0
last:   .word   0
col:    .word   0
bufa:   .word   0, 0, 0, 0, 0, 0, 0, 0

