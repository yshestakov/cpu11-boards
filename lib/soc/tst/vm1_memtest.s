/ SPDX-License-Identifier: MIT
/ vm1_memtest - the vm1 variant of vm2_memtest.s (only the start differs). vm2_memtest - the vm2 (no MMU, 16-bit address space) writes and verifies a pattern over 8 KB .. 56 KB (020000 .. 0157776),
/ the RAM that is behind the DDR3 on the QA7 target vm2_ddr3_mem (the image itself and the stack are below 8 KB)
/
/   prints:  M  W  V  then  OK  or  ERR <octal address of the first bad word>,  CR LF  @
/ The vm2 starts through the words 0 and 2 (PC, PSW), 024/026 are filled too for the CPUs that use them.

        XCSR    = 0177564
        XBUF    = 0177566
        FIRST   = 020000
        LAST    = 0160000               / the I/O page

        .text
        . = 0
        .word 0137, start               / jmp @#start: the vm1 executes at address 0 after the reset
        . = 024
        .word start, 0340

        . = 01000
start:  mov     $01000, sp
        mov     $0115, r3               / 'M'
        jsr     pc, putc

        mov     $FIRST, r1              / write pass: the word at an address holds the address + 052525
1:      mov     r1, r0
        add     $052525, r0
        mov     r0, (r1)+
        cmp     r1, $LAST
        bne     1b
        mov     $0127, r3               / 'W'
        jsr     pc, putc

        clr     r5                      / verify pass: the number of bad words
        mov     $FIRST, r1
2:      mov     r1, r0
        add     $052525, r0
        cmp     (r1)+, r0
        beq     3f
        tst     r5
        bne     4f
        mov     r1, saved               / the first bad word (the address after it)
4:      inc     r5
3:      cmp     r1, $LAST
        bne     2b
        mov     $0126, r3               / 'V'
        jsr     pc, putc

        tst     r5
        bne     bad
        mov     $0117, r3               / 'O'
        jsr     pc, putc
        mov     $0113, r3               / 'K'
        jsr     pc, putc
        br      done
bad:    mov     $0105, r3               / 'E'
        jsr     pc, putc
        mov     $0122, r3               / 'R'
        jsr     pc, putc
        jsr     pc, putc
        mov     $040, r3
        jsr     pc, putc
        mov     saved, r1
        clc
        rol     r1                      / the first digit: bit 15
        mov     $060, r3
        adc     r3
        jsr     pc, putc
        mov     $5, r4                  / five more digits of three bits
5:      clr     r2
        rol     r1
        rol     r2
        rol     r1
        rol     r2
        rol     r1
        rol     r2
        mov     r2, r3
        add     $060, r3
        jsr     pc, putc
        dec     r4
        bne     5b
done:   mov     $015, r3
        jsr     pc, putc
        mov     $012, r3
        jsr     pc, putc
        mov     $0100, r3               / '@'
        jsr     pc, putc
        br      .

putc:   tstb    *$XCSR
        bpl     putc
        movb    r3, *$XBUF
        rts     pc

saved:  .word 0
