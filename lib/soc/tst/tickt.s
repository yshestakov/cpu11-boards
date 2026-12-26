/ SPDX-License-Identifier: MIT
/ tickt - does the line clock (vector 0100, 50 Hz with the key SW0) interrupt the CPU? Prints the number of ticks after a delay loop, eight times; start address 01000.
/ A second run with the priority left at 7 (the loader's) shows whether the interrupt is only masked.
        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $tick, 0100
        mov     $0340, 0102
        mov     $banner, r0
        jsr     pc, puts
        clr     -(sp)                   / PSW 0
        mov     $1f, -(sp)
        rti
1:      mov     $010, r5
2:      clr     r4
3:      dec     r4
        bne     3b
        mov     ticks, r0
        jsr     pc, put16
        mov     psw, r0
        jsr     pc, crlf
        dec     r5
        bne     2b
halt1:  br      halt1
tick:   inc     ticks
        rti
banner: .byte   015, 012
        .asciz  "ticks"
        .even
ticks:  .word   0
psw:    .word   0
        .include "sdlib.s"
