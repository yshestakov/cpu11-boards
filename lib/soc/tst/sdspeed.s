/ SPDX-License-Identifier: MIT
/ sdspeed - the speed of the SD card measured with the counters wb_timer (docs/sdcard.md): for each divider of the table `speeds` the first NSEC sectors of /DCIM/100_PANA/P1000001.JPG are read
/ and thrown away; the line "SPD <divider> CLK <hi> <lo> BUS <hi> <lo>" shows the time in clock cycles (20 ns at 50 MHz) and the bus cycles of the CPU. No line clock is needed.
/ The first line shows KHZ (the clock of the counters in kHz). Loaded from a tape by the boot ROM, start address 01000.

        TMR     = 0177500               / CLK_L, CLK_H, BUS_L, BUS_H, KHZ (wb_timer, DE0_TIMER)
        BUF     = 020000                / a sector of the card
        NSEC    = 01000                 / the sectors read in the speed test: 512 = 256 KB
        USEDIV  = 3                     / the divider for the transfer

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
        jsr     pc, mount
        mov     $khzmsg, r0
        jsr     pc, puts
        mov     TMR+010, r0
        jsr     pc, put16

        / the file
        .ifdef  NANO
        clr     dcl                     / the root: the file of the card of the Nano 9K (a FAT12 volume with IMG_20~1.JPG in the root)
        mov     $namef, r0
        jsr     pc, finddir
        bcc     39f
        jmp     nofile
        .else
        clr     dcl                     / the root
        mov     $name1, r0
        jsr     pc, finddir
        bcc     19f
        jmp     nofile
19:
        mov     fclu, dcl
        mov     $name2, r0
        jsr     pc, finddir
        bcc     29f
        jmp     nofile
29:
        mov     fclu, dcl
        mov     $name3, r0
        jsr     pc, finddir
        bcc     39f
        jmp     nofile
        .endif
39:
        mov     $filemsg, r0
        jsr     pc, puts
        mov     fclu, r0
        jsr     pc, put16
        mov     fszh, r2
        mov     fszl, r1
        jsr     pc, putdec
        jsr     pc, crlf

        / 1. the speed of the card
        mov     $speeds, spp
2:      mov     *spp, r0                / 0 ends the table
        beq     5f
        jsr     pc, setphy
        mov     $spdmsg, r0
        jsr     pc, puts
        mov     curn, r0
        jsr     pc, put16
        clr     sendf
        clr     leftl                   / NSEC * 512 bytes as a 32 bit number: the high word is NSEC / 128
        mov     $4, lefth
        mov     fclu, dcl
        mov     TMR, tstart             / CLK_L first: it latches CLK_H
        mov     TMR+2, tstart+2
        mov     TMR+4, bstart
        mov     TMR+6, bstart+2
        jsr     pc, rdfile
        mov     TMR, r4
        mov     TMR+2, r5
        mov     TMR+4, r1
        mov     TMR+6, r2
        sub     tstart, r4              / 32 bit differences
        sbc     r5
        sub     tstart+2, r5
        sub     bstart, r1
        sbc     r2
        sub     bstart+2, r2
        mov     $clkmsg, r0
        jsr     pc, puts
        mov     r5, r0
        jsr     pc, put16
        mov     r4, r0
        jsr     pc, put16
        mov     r1, -(sp)
        mov     r2, -(sp)
        mov     $busmsg, r0
        jsr     pc, puts
        mov     (sp)+, r0
        jsr     pc, put16
        mov     (sp)+, r0
        jsr     pc, put16
        jsr     pc, crlf
        add     $2, spp
        br      2b

5:      mov     $endmsg, r0
        jsr     pc, puts
halt1:  br      halt1

nofile: mov     $nfmsg, r0
        jsr     pc, puts
halt2x: br      halt2x

/ finddir: r0 = the name (11 characters) to look for in the directory that starts at the cluster `dcl` (0: the root); C clear: found, fclu, fszl, fszh are set
finddir:
        mov     r0, fname
        clr     ddone
        tst     dcl
        bne     6f
        mov     rootl, lbal             / the root directory: rsec sectors in a row
        mov     rooth, lbah
        mov     rsec, secn
1:      mov     $BUF, r0
        jsr     pc, readsec
        bcc     2f
        jmp     fail
2:      jsr     pc, scanbuf
        bcc     9f
        tst     ddone
        bne     8f
        inc     lbal
        bne     3f
        inc     lbah
3:      dec     secn
        bne     1b
        br      8f
6:      mov     dcl, r0                 / a subdirectory: the chain of clusters
        jsr     pc, clus2lba
        mov     spc, secn
12:     mov     $BUF, r0
        jsr     pc, readsec
        bcc     13f
        jmp     fail
13:     jsr     pc, scanbuf
        bcc     9f
        tst     ddone
        bne     8f
        inc     lbal
        bne     14f
        inc     lbah
14:     dec     secn
        bne     12b
        mov     dcl, r0
        jsr     pc, fatnext
        mov     r0, dcl
        cmp     r0, $07770
        bhis    8f
        cmp     r0, $2
        blo     8f
        br      6b
8:      sec
        rts     pc
9:      clc
        rts     pc

/ scanbuf: the 16 entries of the sector in BUF: C clear if the name at `fname` is there (fclu, fszl, fszh); `ddone` is set at the first entry that was never used
scanbuf:
        mov     $BUF, r4
        mov     $020, r5
1:      tstb    (r4)
        bne     2f
        inc     ddone
        sec
        rts     pc
2:      mov     r4, r1
        mov     fname, r2
        mov     $013, r3
3:      cmpb    (r1)+, (r2)+
        bne     4f
        dec     r3
        bne     3b
        mov     032(r4), fclu
        mov     034(r4), fszl
        mov     036(r4), fszh
        clc
        rts     pc
4:      add     $040, r4
        dec     r5
        bne     1b
        sec
        rts     pc

/ rdfile: reads `leftl:lefth` bytes of the file that starts at the cluster `dcl`, sector after sector along the chain; if `sendf` is not 0 the bytes go to the console
/ (and their sum, mod 65536, to `sum`)
rdfile:
1:      mov     dcl, r0
        jsr     pc, clus2lba
        mov     spc, secn
2:      mov     $BUF, r0
        jsr     pc, readsec
        bcc     3f
        jmp     fail
3:      mov     $01000, r4              / the bytes of this sector: 512, or what is left
        tst     lefth
        bne     5f
        cmp     leftl, r4
        bhis    5f
        mov     leftl, r4
5:      tst     sendf
        beq     6f
        jsr     pc, sendbuf
6:      sub     r4, leftl
        sbc     lefth
        mov     leftl, r0
        bis     lefth, r0
        beq     9f
        inc     lbal
        bne     7f
        inc     lbah
7:      dec     secn
        bne     2b
        mov     dcl, r0
        jsr     pc, fatnext
        mov     r0, dcl
        cmp     r0, $07770
        bhis    9f
        cmp     r0, $2
        blo     9f
        br      1b
9:      rts     pc

/ sendbuf: r4 bytes of BUF to the console, their sum added to `sum`; keeps r4
sendbuf:
        mov     $BUF, r0
        mov     r4, r1
        mov     sum, r2
1:      movb    (r0)+, r3
        mov     r3, r5
        bic     $0177400, r5
        add     r5, r2
        jsr     pc, putc
        dec     r1
        bne     1b
        mov     r2, sum
        rts     pc

khzmsg: .byte   015, 012
        .asciz  "KHZ "
banner: .byte   015, 012
        .asciz  "SD card, speed with wb_timer"
filemsg:.byte   015, 012
        .asciz  "FILE cluster "
spdmsg: .byte   015, 012
        .asciz  "SPD "
clkmsg: .asciz  "CLK "
busmsg: .asciz  " BUS "
datamsg:.byte   015, 012
        .asciz  "DATA "
endmsg: .byte   015, 012
        .asciz  "END"
nfmsg:  .byte   015, 012
        .asciz  "file not found"
namef:  .ascii  "IMG_20~1JPG"
name1:  .ascii  "DCIM       "
name2:  .ascii  "100_PANA   "
name3:  .ascii  "P1000001JPG"
        .even
        .ifdef  NANO
speeds: .word   2, 3, 4, 6, 010, 0               / the dividers count system clocks of 22.5 .. 49.5 MHz (see sdrawspeed.s)
        .else
speeds: .word   2, 3, 4, 6, 010, 014, 020, 0
        .endif
spp:    .word   0
tstart: .word   0, 0
bstart: .word   0, 0
fname:  .word   0
fclu:   .word   0
fszl:   .word   0
fszh:   .word   0
dcl:    .word   0
secn:   .word   0
ddone:  .word   0
leftl:  .word   0
lefth:  .word   0
sendf:  .word   0
sum:    .word   0

        .include "sdfat.s"
        .include "sdlib.s"
