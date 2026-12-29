/ SPDX-License-Identifier: MIT
/ sdcpuload - how much CPU time is left during a CMD18 stream, with the CPU copying the blocks out of the FIFOs and with the copy engine of wb_sdio (COPY = 1, docs/wb-sdcopy.md 4.3).
/ The stream is the one of SD.SYS (sdstream.s, polled INT: IE = 0): block n arrives (INT), the command for block n+1 (or CMD12) goes out, block n is copied (mode 0: the CPU from FIFOAS /
/ FIFOBS; mode 1: the engine, GO of CPCTL). The CPU waits for the next event in a work loop that counts its iterations (the "job" of a foreground program: register operations, a store and a load of
/ one word of the PSRAM, one poll of the CSR); the iterations are what is left of the CPU. Reads the card only, needs a bitstream with COPY = 1 (<cpu>_psram_sd_rom_cp_22_5).
/ Prints for the idle wait (64 CMD17 sector reads, nothing copied), the streams of 16 and 4 sectors (NSEC sectors each) in mode 0 and 1, and the idle wait again:
/   "<name> CLK <hh><ll> ITER <hh><ll> WAIT <hh><ll>" = the clocks of the whole run, the iterations of the work loop and the clocks spent inside it (all 32 bits, hex; KHZ is the clock in kHz),
/ the CPU time left is ITER / WAIT(idle) * ITER(idle)^-1 ... in short: left = (ITER / ITERIDLE) * (WAITIDLE / CLK), computed by the host (tools: the README of this directory, docs/wb-sdcopy.md).
/ Then "CHK <n>": the 16 sectors of mode 0 and mode 1 compared (0000 = identical, else the number of the first word that differs plus 1), and "END". A failure prints "FAIL" and the stage.

        TMR     = 0177500               / CLK_L, CLK_H, BUS_L, BUS_H, KHZ (wb_timer)
        CSR     = 0177474               / bit 7 INT, bit 6 IE, bit 5 ERR, bit 4 CPINT (write 1 clears)
        CPADRL  = SD + 060
        CPADRH  = SD + 062
        CPCNT   = SD + 064
        CPCTL   = SD + 070
        CPSTA   = SD + 072
        BUF     = 020000                / the sectors of a stream (16 sectors = 8 KB)
        BUF2    = 040000                / the sectors of the check, read by mode 0
        WK      = 060000                / the word of the work loop
        FIFOAS  = SD + 050
        FIFOBS  = SD + 054
        NSEC    = 01000                 / 512 sectors = 256 KB per run
        NIDLE   = 0100                  / CMD17 reads of the idle wait

        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        .ifndef PHYINIT
        PHYINIT = 0374
        .endif
        mov     $PHYINIT, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        bit     $040000, ocrh           / a block addressed card only
        bne     1f
        jmp     fail
1:      mov     $khzmsg, r0
        jsr     pc, puts
        mov     TMR+010, r0
        jsr     pc, put16
        mov     $0220, *$CSR            / INT and CPINT cleared, IE = 0
        mov     $060000, *$CPSTA
        mov     $0100000, shdn          / the clock stops between the blocks
        mov     $2, r0
        jsr     pc, setphy
        mov     $idlnm, r0
        jsr     pc, idle
        mov     $ctab, cpp
2:      mov     *cpp, r0                / 0 ends the table
        bne     11f
        jmp     5f
11:     mov     r0, scnt
        add     $2, cpp
        clr     mode
3:      jsr     pc, run                 / mode 0, then mode 1
        inc     mode
        cmp     mode, $2
        blo     3b
        jmp     2b

/ the data check and the second idle wait
5:      mov     $16, scnt
        clr     lbal
        clr     lbah
        clr     mode
        mov     $BUF2, sdst
        jsr     pc, strm
        bcc     6f
        jmp     fail
6:      inc     mode
        mov     $BUF, sdst
        jsr     pc, strm
        bcc     7f
        jmp     fail
7:      mov     $BUF, r0
        mov     $BUF2, r1
        mov     $010000, r2             / 4096 words
        jsr     pc, cmpw
        mov     r0, chk
        mov     $idlnm, r0
        jsr     pc, idle
        mov     $chkmsg, r0
        jsr     pc, puts
        mov     chk, r0
        jsr     pc, put16
        mov     $endmsg, r0
        jsr     pc, puts
halt1:  br      halt1

/ idle: 64 CMD17 reads of single sectors, the CPU waits in the work loop and copies nothing; prints the line of the run
idle:   mov     r0, name
        jsr     pc, zero
        mov     $NIDLE, r5
        mov     r5, cnt
        clr     lbal
        clr     lbah
        mov     TMR, r0
        mov     TMR+2, r1
        mov     r0, ta
        mov     r1, ta+2
1:      mov     $0200, *$CSR
        mov     lbal, *$ARGR
        mov     lbah, *$ARGR+2
        mov     $0122, stage
        mov     $ERR+CMDB+R1+MEMB+021, r0       / CMD17 into FIFOA, the data stay there
        mov     r0, *$CMDR
        clr     *$CMDR+2
        mov     $0200, needw
        jsr     pc, wt
        bcc     2f
        jmp     fail
2:      inc     lbal
        dec     cnt
        bne     1b
        jsr     pc, report
        rts     pc

/ run: NSEC sectors in streams of scnt sectors in the mode `mode`; prints the line
run:    mov     nmi, r0                 / the name of the run: CPU16 ENG16 CPU04 ENG04
        asl     r0
        mov     nmtab(r0), r0
        mov     r0, name
        inc     nmi
        jsr     pc, zero
        clr     lbal
        clr     lbah
        mov     $NSEC, secn
        mov     TMR, r0
        mov     TMR+2, r1
        mov     r0, ta
        mov     r1, ta+2
1:      mov     $BUF, sdst
        jsr     pc, strm
        bcc     2f
        jmp     fail
2:      add     scnt, lbal
        adc     lbah
        sub     scnt, secn
        bne     1b
        jsr     pc, report
        rts     pc

/ zero: the accumulators of the iterations and of the time in the work loop; the name (r0 of the caller) is printed by report
zero:   clr     itl
        clr     ith
        clr     wcl
        clr     wch
        rts     pc

/ report: prints "<name> CLK <> ITER <> WAIT <>", the clocks since ta
report: mov     TMR, r0
        mov     TMR+2, r1
        sub     ta, r0
        sbc     r1
        sub     ta+2, r1
        mov     r0, tl
        mov     r1, th
        mov     $015, r3
        jsr     pc, putc
        mov     $012, r3
        jsr     pc, putc
        mov     name, r0
        jsr     pc, puts
        mov     $clkmsg, r0
        jsr     pc, puts
        mov     th, r0
        jsr     pc, put16
        mov     tl, r0
        jsr     pc, put16
        mov     $itrmsg, r0
        jsr     pc, puts
        mov     ith, r0
        jsr     pc, put16
        mov     itl, r0
        jsr     pc, put16
        mov     $wtmsg, r0
        jsr     pc, puts
        mov     wch, r0
        jsr     pc, put16
        mov     wcl, r0
        jsr     pc, put16
        rts     pc

/ wt: the work loop until the bits of `needw` are all set in the CSR; adds the iterations to ith:itl and the clocks to wch:wcl; C is set after a timeout (about 256 K iterations)
wt:     mov     TMR, r0                 / CLK_L first: it latches CLK_H
        mov     TMR+2, r1
        mov     r0, ws
        mov     r1, ws+2
        mov     itl, r2
        mov     ith, r1
        mov     r1, r4
        add     $4, r4
        mov     r4, tmoh
        mov     needw, r5
1:      inc     r2
        bne     2f
        inc     r1
        cmp     r1, tmoh
        beq     9f
2:      add     r3, r4                  / the job: register operations, a store and a load of the PSRAM, the poll of the CSR
        add     r4, r3
        add     r3, r4
        add     r4, r3
        mov     r3, *$WK
        mov     *$WK, r4
        add     r3, r4
        add     r4, r3
        mov     *$CSR, r0
        com     r0
        bit     r5, r0
        bne     1b
        mov     r2, itl
        mov     r1, ith
        mov     TMR, r0
        mov     TMR+2, r1
        sub     ws, r0
        sbc     r1
        sub     ws+2, r1
        add     r0, wcl
        adc     wch
        add     r1, wch
        clc
        rts     pc
9:      mov     $0777, stage
        sec
        rts     pc

/ strm: scnt sectors from lbal:lbah to sdst (a block addressed card), one CMD18; mode 0: the CPU copies, mode 1: the engine; C is set on an error
strm:   mov     $0220, *$CSR            / INT and CPINT cleared, IE = 0
        mov     $060000, *$CPSTA
        mov     $ERR+0200, *$CMDR       / the FIFO pointers to 0
        clr     *$CMDR+2
        mov     lbal, *$ARGR
        mov     lbah, *$ARGR+2
        mov     $0122, stage
        mov     $ERR+CMDB+R1+MEMB+022, r0       / CMD18
        mov     r0, *$CMDR
        clr     *$CMDR+2
        clr     sbi
        mov     $0200, needw
        jsr     pc, wt                  / block 0 has arrived
        bcc     sl0
        jmp     serr
sl0:    bit     $ERR, *$CMDR            / the status of CMD (low half first)
        bne     serr
        bit     $0100, *$CMDR+2
        bne     serr
sl:     mov     $0200, *$CSR            / INT cleared (only the bit that was read)
        mov     sbi, r0
        inc     r0
        cmp     r0, scnt
        bhis    slast
        mov     $MEMB, r0               / the next block into the other FIFO: FIFOB after an even block
        bit     $1, sbi
        bne     3f
        bis     $010000, r0
3:      mov     r0, *$CMDR
        clr     *$CMDR+2
        br      scopy
slast:  clr     *$ARGR                  / CMD12 before the last block is copied
        clr     *$ARGR+2
        mov     $ERR+CMDB+R1B+014, r0
        mov     r0, *$CMDR
        clr     *$CMDR+2
scopy:  tst     mode
        bne     eng
        mov     $FIFOAS, r0
        bit     $1, sbi
        beq     4f
        mov     $FIFOBS, r0
4:      mov     r0, r1
        add     $2, r1
        mov     sdst, r3
        mov     $0100, r5
5:      mov     (r0), (r3)+             / low half first: the first word
        mov     (r1), (r3)+
        mov     (r0), (r3)+
        mov     (r1), (r3)+
        dec     r5
        bne     5b
        mov     r3, sdst
        mov     $0200, needw            / INT: the next block or the CMD12
        br      sw
eng:    mov     sdst, *$CPADRL          / the engine: 128 double words from FIFOA / FIFOB
        clr     *$CPADRH
        mov     $0200, *$CPCNT
        mov     $1, r0
        bit     $1, sbi
        beq     6f
        mov     $3, r0
6:      mov     r0, *$CPCTL
        add     $01000, sdst
        mov     $0220, needw            / INT and CPINT
sw:     jsr     pc, wt
        bcc     8f
        jmp     serr
8:      tst     mode
        beq     10f
        bit     $020000, *$CPSTA        / the ERR bit of the engine
        bne     serr
        mov     $060000, *$CPSTA
        mov     $020, *$CSR             / CPINT cleared
10:     bit     $ERR, *$CMDR            / the status of CMD
        bne     serr
        bit     $0100, *$CMDR+2
        bne     serr
        inc     sbi
        cmp     sbi, scnt
        blo     sl
        clc
        rts     pc
serr:   sec
        rts     pc

/ cmpw: r0, r1 = the blocks, r2 = the number of words; returns r0 = 0 if equal, else the index of the first difference + 1
cmpw:   mov     r2, r3
1:      cmp     (r0)+, (r1)+
        bne     2f
        sob     r3, 1b
        clr     r0
        rts     pc
2:      sub     r3, r2
        mov     r2, r0
        inc     r0
        rts     pc

banner: .byte   015, 012
        .asciz  "SD card, CPU time during CMD18 streams"
khzmsg: .byte   015, 012
        .asciz  "KHZ "
chkmsg: .byte   015, 012
        .asciz  "CHK "
clkmsg: .asciz  " CLK "
itrmsg: .asciz  " ITER "
wtmsg:  .asciz  " WAIT "
endmsg: .byte   015, 012
        .asciz  "END"
        .byte   015, 012, 0
idlnm:  .asciz  "IDLE"
n0:     .asciz  "CPU16"
n1:     .asciz  "ENG16"
n2:     .asciz  "CPU04"
n3:     .asciz  "ENG04"
        .even
nmtab:  .word   n0, n1, n2, n3
nmi:    .word   0
chk:    .word   0
ctab:   .word   16, 4, 0                / sectors per stream
cpp:    .word   0
scnt:   .word   0
sbi:    .word   0
mode:   .word   0
sdst:   .word   0
secn:   .word   0
cnt:    .word   0
name:   .word   0
needw:  .word   0
tmoh:   .word   0
ta:     .word   0, 0
ws:     .word   0, 0
tl:     .word   0
th:     .word   0
itl:    .word   0
ith:    .word   0
wcl:    .word   0
wch:    .word   0

        .include "sdlib.s"
