/ SPDX-License-Identifier: MIT
/ sdmap - a map of the SD card (docs/board-qa7.md); read-only: steps through the card in strides of STRIDE sectors (32 = 16 KB) up to the first read that fails, reads the sector of each step and prints
/ "LBA <hi> <lo> DATA <the first 8 words of the sector>" when the sector is not all zero and the one before was, "LBA <hi> <lo> ZERO" for the opposite. A run of data shorter than STRIDE between two zero steps is not seen.
/ Loaded from a tape by the boot ROM, start address 01000.

        STRIDE  = 040                   / sectors per step: 32 = 16 KB
        DIV     = 2                     / the SD clock divider after the initialisation
        BUF     = 020000                / the sector of the step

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
        clr     pl
        clr     ph
        clr     prev
        clr     nsteps

step:   mov     pl, lbal
        mov     ph, lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     1f
        jmp     finish                  / the end of the card
1:      inc     nsteps
        mov     $BUF, r4                / OR of the 256 words
        mov     $256, r5
        clr     r2
2:      bis     (r4)+, r2
        dec     r5
        bne     2b
        tst     r2
        beq     3f
        mov     $1, r2                  / nonzero
3:      cmp     r2, prev
        beq     5f
        mov     r2, prev
        jsr     pc, plba
        tst     r2
        beq     4f
        mov     $datam, r0
        jsr     pc, puts
        mov     $BUF, r4
        mov     $8, r5
7:      mov     (r4)+, r0
        swab    r0
        jsr     pc, put16
        dec     r5
        bne     7b
        jsr     pc, crlf
        br      5f
4:      mov     $zerom, r0
6:      jsr     pc, puts
        jsr     pc, crlf
5:
        add     $STRIDE, pl
        adc     ph
        jmp     step

finish: mov     $endm, r0
        jsr     pc, puts
        mov     pl, lbal
        mov     ph, lbah
        mov     ph, r0
        jsr     pc, put16
        mov     pl, r0
        jsr     pc, put16
        mov     $stepm, r0
        jsr     pc, puts
        mov     nsteps, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $okmsg, r0
        jsr     pc, puts
halt1:  br      halt1

/ plba: prints "LBA <ph> <pl> " (the step); keeps r0, r1, r2 ... but r3
plba:   mov     r0, -(sp)
        mov     $lbam, r0
        jsr     pc, puts
        mov     ph, r0
        jsr     pc, put16
        mov     pl, r0
        jsr     pc, put16
        mov     (sp)+, r0
        rts     pc

/ text12: r4 = 12 characters, printed and a space after them; keeps r4
text12: mov     r4, -(sp)
        mov     $12, r1
1:      movb    (r4)+, r3
        jsr     pc, putc
        dec     r1
        bne     1b
        mov     $040, r3
        jsr     pc, putc
        mov     (sp)+, r4
        rts     pc

banner: .byte   015, 012
        .asciz  "SD card map"
lbam:   .asciz  "LBA "
datam:  .asciz  "DATA "
zerom:  .asciz  "ZERO"
homem:  .asciz  "HOME "
endm:   .byte   015, 012
        .asciz  "END at LBA "
stepm:  .asciz  " steps "
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
hid:    .ascii  "DECRT11A"
        .even
pl:     .word   0
ph:     .word   0
prev:   .word   0
nsteps: .word   0

        .include "sdlib.s"
