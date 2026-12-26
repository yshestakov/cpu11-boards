/ SPDX-License-Identifier: MIT
/ sdhomes - prints the home block area (the words 0720 .. 0776, the volume ID at 0730 and the system ID at 0760) of the sector after each LBA of the table `lbas` (the boot block is at the LBA, the home block follows);
/ read-only. For the volumes that sdscan / sdmap found with a boot block but sdhome did not recognise. Loaded from a tape by the boot ROM, start address 01000.

        DIV     = 2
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
1:      mov     *tp, r0                 / the low word, 0 and 0 ends the table
        mov     *tp, lbal
        mov     tp, r1
        mov     2(r1), lbah
        bis     lbah, r0
        beq     done
        mov     lbal, hl
        mov     lbah, hh
        add     $1, lbal                / the home block follows the boot block
        adc     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     2f
        jsr     pc, dbg
        jmp     fail
2:      mov     $lbam, r0
        jsr     pc, puts
        mov     hh, r0
        jsr     pc, put16
        mov     hl, r0
        jsr     pc, put16
        mov     $volm, r0
        jsr     pc, puts
        mov     $BUF+0730, r4
        jsr     pc, text12
        mov     $sysm, r0
        jsr     pc, puts
        mov     $BUF+0760, r4
        jsr     pc, text12
        mov     $BUF+0720, r4           / the words 0720 .. 0776, 8 a line
        mov     $3, r5
3:      jsr     pc, crlf
        mov     $8, r1
4:      mov     (r4)+, r0
        swab    r0
        jsr     pc, put16
        dec     r1
        bne     4b
        dec     r5
        bne     3b
        jsr     pc, crlf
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
        .asciz  "BOOT LBA "
volm:   .asciz  " VOL "
sysm:   .asciz  "SYS "
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
        .even
tp:     .word   0
hl:     .word   0
hh:     .word   0
lbas:
        .word   030000, 00
        .word   00, 03
        .word   00, 064
        .word   00, 065
        .word   00, 066
        .word   0161400, 02
        .word   0, 0

        .include "sdlib.s"
