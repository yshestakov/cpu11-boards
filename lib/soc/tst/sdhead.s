/ SPDX-License-Identifier: MIT
/ sdhomes - prints the home block area (the words 0720 .. 0776, the volume ID at 0730 and the system ID at 0760) of the sector after each LBA of the table `lbas` (the boot block is at the LBA, the home block follows);
/ read-only. For the volumes that sdscan / sdmap found with a boot block but sdhome did not recognise. Loaded from a tape by the boot ROM, start address 01000.

        DIV     = 2
        NSEC    = 6                     / the sectors printed from each LBA
        BUF     = 020000

        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        mov     $0374, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        mov     $DIV, r0
        jsr     pc, setphy
        mov     $lbas, tp
1:      mov     *tp, lbal
        mov     tp, r1
        mov     2(r1), lbah
        mov     lbal, r0
        bis     lbah, r0
        beq     done
        mov     $NSEC, secn
5:      mov     $BUF, r0
        jsr     pc, readsec
        bcc     2f
        jsr     pc, dbg
        jmp     fail
2:      mov     $lbam, r0
        jsr     pc, puts
        mov     lbah, r0
        jsr     pc, put16
        mov     lbal, r0
        jsr     pc, put16
        mov     $BUF, r4                / the first 12 words
        mov     $12, r1
4:      mov     (r4)+, r0
        swab    r0
        jsr     pc, put16
        dec     r1
        bne     4b
        add     $1, lbal
        adc     lbah
        dec     secn
        bne     5b
        add     $4, tp
        jmp     1b
done:   mov     $okmsg, r0
        jsr     pc, puts
halt1:  br      halt1

text12: mov     r4, -(sp)
        mov     $12, r1
1:      movb    (r4)+, r3
        cmp     r3, $040
        bhis    2f
        mov     $056, r3
2:      jsr     pc, putc
        dec     r1
        bne     1b
        mov     $040, r3
        jsr     pc, putc
        mov     (sp)+, r4
        rts     pc

banner: .byte   015, 012
        .asciz  "SD card, home blocks"
lbam:   .byte   015, 012
        .asciz  "LBA "
volm:   .asciz  " VOL "
sysm:   .asciz  "SYS "
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
        .even
tp:     .word   0
secn:   .word   0
hl:     .word   0
hh:     .word   0
lbas:
        .word   00, 064
        .word   00, 066
        .word   030000, 00
        .word   0, 0

        .include "sdlib.s"
