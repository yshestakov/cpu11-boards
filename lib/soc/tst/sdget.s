/ SPDX-License-Identifier: MIT
/ sdget - reads a file of the FAT12 volume on the SD card of the DE0 (wb_sdio, docs/sdcard.md) and sends it to the host on the console; measures the speed. Start address 01000.
/
/ The file is /DCIM/100_PANA/P1000001.JPG (names2 .. name3 below, 11 characters: 8 of the name, 3 of the extension, blanks at the end). Read-only.
/
/ The time comes from the line clock: the event input of the CPU, 50 Hz while the key SW0 is on (the board or a virtual key of the panel), vector 0100, 20 ms a tick. The program
/ lowers the priority of the CPU so that it takes the interrupt. With a stopped clock (SW0 off) all the times are 0.
/
/ 1. the speed of the card: for each divider of the table `speeds` the first NSEC sectors (512 bytes) of the file are read through the chain of clusters and thrown away; the program
/    prints "SPD <divider> T <ticks>" (the number of ticks of 20 ms for NSEC sectors). The SD clock falls with the divider (see docs/sdcard.md: about the system clock / (4 * divider) for the larger ones).
/ 2. the file: the clock goes back to the divider that sdls chose (3), the console gets "DATA <size>", CR LF, the bytes of the file, then CR LF "END <sum of the bytes mod 65536> <ticks>"
/    (hexadecimal). The console is the bottleneck: wb_soc paces it at BAUD_RATE (115200: 11.5 KB/s; the target vm2_sdram_sd_fast has 400000: 40 KB/s).

        BUF     = 020000                / a sector of the card
        NSEC    = 01000                 / the sectors read in the speed test: 512 = 256 KB
        USEDIV  = 3                     / the divider for the transfer

        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $tick, 0100             / the line clock: vector 0100, priority 7 in the handler
        mov     $0340, 0102
        clr     -(sp)                   / PSW 0: the CPU takes interrupts
        mov     $1f, -(sp)
        rti
1:      mov     $banner, r0
        jsr     pc, puts
        mov     $0374, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        jsr     pc, mount
        mov     $tkmsg, r0
        jsr     pc, puts
        mov     ticks, r0
        jsr     pc, put16

        / the file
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
        mov     $tmsg, r0
        jsr     pc, puts
        clr     sendf
        clr     leftl                   / NSEC * 512 bytes as a 32 bit number: the high word is NSEC / 128
        mov     $4, lefth
        mov     fclu, dcl
        mov     ticks, tstart
        jsr     pc, rdfile
        mov     ticks, r0
        sub     tstart, r0
        jsr     pc, put16
        jsr     pc, crlf
        add     $2, spp
        br      2b

        / 2. the file
5:      mov     $USEDIV, r0
        jsr     pc, setphy
        mov     $datamsg, r0
        jsr     pc, puts
        mov     fszl, r1
        mov     fszh, r2
        jsr     pc, putdec
        jsr     pc, crlf
        clr     sum
        mov     $1, sendf
        mov     fszl, leftl
        mov     fszh, lefth
        mov     fclu, dcl
        mov     ticks, tstart
        jsr     pc, rdfile
        mov     ticks, r4
        sub     tstart, r4
        mov     $endmsg, r0
        jsr     pc, puts
        mov     sum, r0
        jsr     pc, put16
        mov     r4, r0
        jsr     pc, put16
        jsr     pc, crlf
halt1:  br      halt1

nofile: mov     $nfmsg, r0
        jsr     pc, puts
halt2x: br      halt2x

/ tick: the line clock
tick:   inc     ticks
        rti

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

tkmsg:  .byte   015, 012
        .asciz  "ticks after mount "
banner: .byte   015, 012
        .asciz  "SD card, read a file"
filemsg:.byte   015, 012
        .asciz  "FILE cluster "
spdmsg: .byte   015, 012
        .asciz  "SPD "
tmsg:   .asciz  "T "
datamsg:.byte   015, 012
        .asciz  "DATA "
endmsg: .byte   015, 012
        .asciz  "END "
nfmsg:  .byte   015, 012
        .asciz  "file not found"
name1:  .ascii  "DCIM       "
name2:  .ascii  "100_PANA   "
name3:  .ascii  "P1000001JPG"
        .even
speeds: .word   2, 3, 4, 6, 010, 014, 020, 0
spp:    .word   0
ticks:  .word   0
tstart: .word   0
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
