/ SPDX-License-Identifier: MIT
/ sdscan - looks for more volumes on the SD card (docs/board-qa7.md); read-only. The program steps through the card in strides of STRIDE sectors (2048 = 1 MB) up to the end of the card (the first read that fails) and for each step
/ - reads the sector and tells whether it is all zero; a line "LBA <hi> <lo> DATA" or "ZERO" is printed only when the state changes (the first sector counts as the zero before it),
/ - reads the next sector and looks for the system ID "DECRT11A" of an RT-11 home block at 0760; "LBA <hi> <lo> HOME <volume id> <system id>" says that a volume starts one block before it.
/ A volume that does not start at a multiple of STRIDE sectors is not seen. Loaded from a tape by the boot ROM, start address 01000.

        STRIDE  = 04000                 / sectors per step: 2048 = 1 MB
        DIV     = 2                     / the SD clock divider after the initialisation
        BUF     = 020000                / the sector of the step
        BUF2    = 021000                / the sector after it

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
        br      6f
4:      mov     $zerom, r0
6:      jsr     pc, puts
        jsr     pc, crlf
5:
        / the next sector: a home block?
        add     $1, lbal
        adc     lbah
        mov     $BUF2, r0
        jsr     pc, readsec
        bcs     7f
        cmp     BUF2+0760, hid
        bne     7f
        cmp     BUF2+0762, hid+2
        bne     7f
        cmp     BUF2+0764, hid+4
        bne     7f
        cmp     BUF2+0766, hid+6
        bne     7f
        jsr     pc, plba                / the home block is at LBA + 1: the volume starts at LBA
        mov     $homem, r0
        jsr     pc, puts
        mov     $BUF2+0730, r4
        jsr     pc, text12
        mov     $BUF2+0760, r4
        jsr     pc, text12
        jsr     pc, crlf
7:      add     $STRIDE, pl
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
        .asciz  "SD card scan"
lbam:   .asciz  "LBA "
datam:  .asciz  "DATA"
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
