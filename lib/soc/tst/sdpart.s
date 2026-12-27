/ SPDX-License-Identifier: MIT
/ sdpart - READ ONLY: prints the partition table of the SD card (sector 0), whether sector 1 is empty and the key fields of the exFAT boot sector of partition 1
/ (docs/rt11_sd.md); for the Tang Nano 9K targets <cpu>_psram_sd_rom_22_5 (build_sd_nano.sh, tape sdpart_nano.lda, start 01000). Nothing is written to the card.
/ Console (every number is a 16 bit hex number, 32 bit values as high word, low word):
/   MBR sig            the word at byte 510 (AA55)
/   P<i> type start size    the four entries
/   S1 or              the OR of the 256 words of sector 1 (0000 = empty)
/   BS name            the 8 characters at byte 3 of the boot sector of partition 1 (EXFAT)
/   F off value        the words at the byte offsets 80 .. 98, 108, 110, 510: FatOffset, FatLength, ClusterHeapOffset, ClusterCount, FirstClusterOfRootDirectory
/                      (32 bit, low word first at each offset), shifts at 108 (bytes per sector, sectors per cluster), 110, the signature
        BUF     = 020000
        .ifndef PHYINIT
        PHYINIT = 0374
        .endif
        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        mov     $PHYINIT, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        clr     lbal
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     1f
        jmp     rerr
1:      mov     $sigm, r0
        jsr     pc, puts
        mov     BUF+0776, r0
        jsr     pc, put16
        clr     ix
2:      mov     $pm, r0
        jsr     pc, puts
        mov     ix, r0
        inc     r0
        jsr     pc, put16
        mov     ix, r2
        asl     r2
        asl     r2
        asl     r2
        asl     r2                      / 16 * i
        add     $BUF+0676, r2
        mov     r2, ep
        movb    4(r2), r0
        bic     $0177400, r0
        jsr     pc, put16
        mov     ep, r2
        mov     012(r2), r0             / start, high
        jsr     pc, put16
        mov     ep, r2
        mov     010(r2), r0             / start, low
        jsr     pc, put16
        mov     ep, r2
        mov     016(r2), r0             / size, high
        jsr     pc, put16
        mov     ep, r2
        mov     014(r2), r0             / size, low
        jsr     pc, put16
        tst     ix
        bne     3f
        mov     ep, r2                  / partition 1: remember where it starts
        mov     010(r2), p1l
        mov     012(r2), p1h
3:      inc     ix
        cmp     ix, $4
        blo     2b
        / sector 1
        mov     $1, lbal
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     4f
        jmp     rerr
4:      mov     $BUF, r2
        clr     r1
        mov     $0400, r5
5:      bis     (r2)+, r1
        dec     r5
        bne     5b
        mov     $s1m, r0
        jsr     pc, puts
        mov     r1, r0
        jsr     pc, put16
        / the boot sector of partition 1
        mov     p1l, lbal
        mov     p1h, lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     6f
        jmp     rerr
6:      mov     $bsm, r0
        jsr     pc, puts
        mov     $BUF+3, r2
        mov     $8, r4
7:      movb    (r2)+, r3
        mov     r2, ep
        mov     r4, cnt
        jsr     pc, putc
        mov     ep, r2
        mov     cnt, r4
        dec     r4
        bne     7b
        mov     $offs, r2
        mov     r2, ep
8:      mov     ep, r2
        mov     (r2)+, r1
        beq     9f
        mov     r2, ep
        mov     r1, op
        mov     $fm, r0
        jsr     pc, puts
        mov     op, r0
        jsr     pc, put16
        mov     op, r2
        add     $BUF, r2
        mov     (r2), r0
        jsr     pc, put16
        br      8b
9:      mov     $donem, r0
        jsr     pc, puts
hdone:  br      hdone
rerr:   mov     $rem, r0
        jsr     pc, puts
hrerr:  br      hrerr

ix:     .word   0
ep:     .word   0
cnt:    .word   0
op:     .word   0
p1l:    .word   0
p1h:    .word   0
offs:   .word   0120, 0122, 0124, 0126, 0130, 0132, 0134, 0136, 0140, 0142, 0154, 0156, 0776, 0
banner: .byte   015, 012
        .asciz  "SD partitions (read only)"
sigm:   .byte   015, 012
        .asciz  "MBR sig "
pm:     .byte   015, 012
        .asciz  "P"
s1m:    .byte   015, 012
        .asciz  "S1 or "
bsm:    .byte   015, 012
        .asciz  "BS name "
fm:     .byte   015, 012
        .asciz  "F "
rem:    .byte   015, 012
        .asciz  "FAIL RD ERR"
        .byte   015, 012, 0
donem:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
        .even

        .include "sdlib.s"
