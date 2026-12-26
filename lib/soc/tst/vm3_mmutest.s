/ SPDX-License-Identifier: MIT
/ vm3_mmutest - the vm3 with the MMU in 22-bit mode writes and verifies a pattern over the physical memory 64 KB .. 2 MB
/ (the RAM window of the DDR3 target, QA7_MEM_AW = 20) through a window (kernel page 5), prints the result on the console
/
/   prints:  M            started, MMU test follows
/            W            write pass done
/            V            verify pass done
/            OK<CR><LF>   or   ERR <octal PAR of the first bad window><CR><LF>      then  @
/ The vm3 starts through the vector 024 / 026 (PC, PSW). Pages 0..6 of the kernel space map the first 56 KB onto themselves.

        XCSR    = 0177564
        XBUF    = 0177566
        SR0     = 0177572
        SR3     = 0172516
        KIPDR0  = 0172300
        KIPAR0  = 0172340
        KIPAR5  = 0172352
        KIPAR7  = 0172356
        WINDOW  = 0120000               / virtual address of page 5
        FIRST   = 01000                 / PAR of the first window: 64 KB / 64 = 01000 octal
        LAST    = 0100000               / PAR after the last: 2 MB / 64

        .text
        . = 0
        .word 0, 0, 0, 0, 0, 0
        . = 024
        .word start, 0340

        . = 01000
start:  mov     $01000, sp
        mov     $0115, r3               / 'M'
        jsr     pc, putc

        / kernel pages 0..7: PAR = page * 0200 (8 KB in units of 64 bytes), PDR = 077406 (127 blocks, read/write)
        mov     $KIPAR0, r1
        mov     $KIPDR0, r2
        clr     r0
1:      mov     r0, (r1)+
        mov     $077406, (r2)+
        add     $0200, r0
        cmp     r1, $KIPAR0+020
        bne     1b
        mov     $0177600, *$KIPAR7      / page 7 = the I/O page, physical 17760000
        mov     $020, *$SR3             / 22-bit mapping
        mov     $1, *$SR0               / the MMU on

        / write pass
        mov     $FIRST, r4
2:      mov     r4, *$KIPAR5
        mov     $WINDOW, r1
        mov     r4, r0
        add     $052525, r0             / the pattern: a different start per window, +1 per word
        mov     $4096, r2
3:      mov     r0, (r1)+
        inc     r0
        dec     r2
        bne     3b
        add     $0200, r4
        cmp     r4, $LAST
        bne     2b
        mov     $0127, r3               / 'W'
        jsr     pc, putc

        / verify pass
        clr     r5                      / the number of bad windows
        clr     r1                      / PAR of the first bad window
        mov     $FIRST, r4
4:      mov     r4, *$KIPAR5
        mov     $WINDOW, r1
        mov     r4, r0
        add     $052525, r0
        mov     $4096, r2
5:      cmp     (r1)+, r0
        bne     6f
        inc     r0
        dec     r2
        bne     5b
        br      7f
6:      tst     r5
        bne     8f
        mov     r4, saved               / the first bad window
8:      inc     r5
7:      add     $0200, r4
        cmp     r4, $LAST
        bne     4b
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
9:      clr     r2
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
        bne     9b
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
