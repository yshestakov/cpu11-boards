/ SPDX-License-Identifier: MIT
/ sdwr - the CMD24 write test of wb_sdio on the Tang Nano 9K targets <cpu>_psram_sd_rom_22_5 (the .lda tape is built by build_sdwr.sh; docs/rt11_sd.md, work package 0).
/ IT WRITES TO THE CARD, only to the sectors WLBA .. WLBA + WCNT - 1 that the person who builds the tape names (there is NO default: the assembly stops without WLBAL).
/ The build refuses the sectors 0 (the MBR) and 1 (reserved for the boot record of docs/rt11_sd.md). The sectors before and after the range are only read.
/   Probe (WEN = 0, the default): reads the range, prints for every sector Z (all zero) or D (data) and the first word. Nothing is written.
/   Write (WEN = 1): refuses to start unless every sector of the range is all zero (WFORCE = 1 overrides: the content is saved and restored anyway, but a restore
/   that fails would lose it). Per sector: the original is saved in RAM, a pattern that differs per sector is written (CMD24) and read back (CMD17) and compared,
/   a second pass compares all sectors again, the neighbours (WLBA - 1 and WLBA + WCNT) must not change, one more write is done with the interrupt enabled
/   (the CSR: INT and the card busy bit at the first interrupt), then the saved content is written back and compared.
/ Console lines (every number is a 16 bit hex number):
/   SCRATCH h l n        the range: high and low word of the first sector, the count
/   S<i> Z|D w           the probe of the sector i: all zero / data, the first word
/   W1 hi csr polls      the first CMD24: the high half of CMD when the controller became idle (bit 4 = 0010 hex: the card still busy), the CSR then (0080 hex: INT),
/                        the number of polls of CMD until the card was released (0 = never busy when seen)
/   WR n m               differing words after each write (n) and in the second pass (m): 0 0
/   ADJ n                differing words of the two neighbour sectors: 0
/   IRQ k lo hi csr      interrupts of the write with IE = 1, CMD (low, high) read by the first one, the CSR after the transfer
/   IRQV n               differing words of that write read back: 0
/   REST n               differing words after the restore: 0
/ then "OK" if all counts are as above and at least one interrupt came, else "FAIL WR". "FAIL" with "RD ERR" / "WR ERR" stops at an error of the controller or of the
/ card (the restore is tried first).
        .ifndef WLBAL
        .error "WLBAL (and WLBAH) are required: the first sector that the test may write; use build_sdwr.sh"
        .endif
        .ifndef WLBAH
        WLBAH = 0
        .endif
        .ifndef WCNT
        WCNT = 4
        .endif
        .ifndef WEN
        WEN = 0
        .endif
        .ifeq WLBAH
        .iflt WLBAL - 2
        .error "the sectors 0 (MBR) and 1 (boot record) are not scratch sectors"
        .endif
        .endif
        .ifgt WCNT - 8
        .error "WCNT is at most 8"
        .endif
        .iflt WCNT - 1
        .error "WCNT is at least 1"
        .endif
        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $start, *$024
        mov     $0340, *$026
        mov     $banner, r0
        jsr     pc, puts
        .ifndef PHYINIT
        PHYINIT = 0374
        .endif
        mov     $PHYINIT, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        CSR     = SD + 074
        SAVE    = 020000                / WCNT sectors of 512 bytes: the original content
        PAT     = 030000
        RB      = 031000
        ADJ0    = 032000                / the neighbours before the test
        ADJ1    = 033000
        ADJ2    = 034000                / and after it
        ADJ3    = 035000
        mov     $isr, *$0200
        mov     $0240, *$0202
        mov     $scrm, r0
        jsr     pc, puts
        mov     $WLBAH, r0
        jsr     pc, pv
        mov     $WLBAL, r0
        jsr     pc, pv
        mov     $WCNT, r0
        jsr     pc, put16
        jsr     pc, crlf
        / the probe: read the range into SAVE
        clr     ix
        clr     nonz
1:      mov     ix, r3
        jsr     pc, setlba
        jsr     pc, bufof
        jsr     pc, readsec
        bcc     2f
        jmp     rderr
2:      jsr     pc, bufof
        mov     r0, r2
        jsr     pc, orbuf               / r1 = the OR of the words
        mov     $0132, r4               / 'Z'
        tst     r1
        beq     3f
        mov     $0104, r4               / 'D'
        inc     nonz
3:      mov     r4, -(sp)
        mov     $0123, r3               / 'S'
        jsr     pc, putc
        mov     ix, r3
        add     $060, r3
        jsr     pc, putc
        mov     $040, r3
        jsr     pc, putc
        mov     (sp)+, r3
        jsr     pc, putc
        mov     $040, r3
        jsr     pc, putc
        jsr     pc, bufof
        mov     (r0), r0
        jsr     pc, put16
        jsr     pc, crlf
        inc     ix
        cmp     ix, $WCNT
        blo     1b
        .if WEN
        .ifndef WFORCE
        tst     nonz
        beq     4f
        mov     $nonzm, r0
        jsr     pc, puts
hwn2:   br      hwn2
4:
        .endif
        .else
        mov     $probem, r0
        jsr     pc, puts
hwp1:   br      hwp1
        .endif
        .if WEN
        .ifdef WTRACE
        / the timing trace: ONE write (CMD24) of the first sector of the range, polled (IE = 0, INT cleared first). CMD (low, high) and the CSR are sampled
        / back to back; a line is stored when one of the three changed: sample number, CMD low, CMD high (bit 4 = 0010 hex: card busy), CSR.
        / Then the saved content is written back and compared (TREST), then the trace is printed.
        TR      = 040000
        TREND   = TR + 01400
        clr     ix
        jsr     pc, mkpat
        clr     r3
        jsr     pc, setlba
        mov     $0200, *$CSR            / clear INT, IE = 0
        mov     $PAT, r0
        jsr     pc, wrstart
        mov     $TR, r4
        clr     r0
        clr     r5
        mov     $-1, plo
        mov     $-1, phi
        mov     $-1, pcs
tl:     mov     *$CMDR, r1
        mov     *$CMDR+2, r2
        mov     *$CSR, r3
        cmp     r1, plo
        bne     tn
        cmp     r2, phi
        bne     tn
        cmp     r3, pcs
        beq     ts
tn:     mov     r1, plo
        mov     r2, phi
        mov     r3, pcs
        cmp     r4, $TREND
        bhis    ts
        mov     r0, (r4)+
        mov     r1, (r4)+
        mov     r2, (r4)+
        mov     r3, (r4)+
ts:     bit     $064000, r1             / controller idle and the card not busy: count, else restart the count
        bne     tq
        bit     $020, r2
        bne     tq
        inc     r5
        br      tc
tq:     clr     r5
tc:     inc     r0
        beq     tdone
        cmp     r5, $4000
        blo     tl
tdone:  mov     r4, trend
        mov     r0, tsamp
        / the restore of the first sector, compared
        clr     ix
        clr     r3
        jsr     pc, setlba
        mov     $SAVE, r0
        jsr     pc, wrstart
        jsr     pc, wrwait
        bcs     trwe
        clr     r3
        jsr     pc, setlba
        mov     $RB, r0
        jsr     pc, readsec
        bcs     trwe
        mov     $SAVE, r0
        mov     $RB, r1
        jsr     pc, cmpbuf
        mov     r2, bad5
        mov     $trm, r0
        jsr     pc, puts
        mov     tsamp, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $TR, r2
trp:    cmp     r2, trend
        bhis    trq
        mov     r2, -(sp)
        mov     (r2)+, r0
        jsr     pc, pv
        mov     (sp), r2
        mov     2(r2), r0
        jsr     pc, pv
        mov     4(r2), r0
        jsr     pc, pv
        mov     6(r2), r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     (sp)+, r2
        add     $010, r2
        br      trp
trq:    mov     $restm, r0
        jsr     pc, puts
        mov     bad5, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $okmsg, r0
        jsr     pc, puts
trh:    br      trh
trwe:   mov     $wrem, r0
        jsr     pc, puts
trh2:   br      trh2
plo:    .word   0
phi:    .word   0
pcs:    .word   0
trend:  .word   0
tsamp:  .word   0
trm:    .byte   015, 012
        .asciz  "TRACE samples "
        .even
        .endif
        / the neighbours before the test
        mov     $-1, r3
        jsr     pc, setlba
        mov     $ADJ0, r0
        jsr     pc, readsec
        bcs     rderr
        mov     $WCNT, r3
        jsr     pc, setlba
        mov     $ADJ1, r0
        jsr     pc, readsec
        bcs     rderr
        / the write and the read back of every sector
        clr     bad1
        clr     bad2
        clr     bad3
        clr     ix
10:     jsr     pc, mkpat
        mov     ix, r3
        jsr     pc, setlba
        mov     $PAT, r0
        jsr     pc, wrstart
        jsr     pc, wrwait
        bcs     wrerr
        tst     ix
        bne     11f
        mov     w1h, f1h                / the timing of the first write
        mov     w1c, f1c
        mov     wpl, fpl
11:     jsr     pc, readbk
        add     r2, bad1
        inc     ix
        cmp     ix, $WCNT
        blo     10b
        / the second pass: all sectors again
        clr     ix
12:     jsr     pc, mkpat
        jsr     pc, readbk
        add     r2, bad2
        inc     ix
        cmp     ix, $WCNT
        blo     12b
        / the neighbours after the test
        mov     $-1, r3
        jsr     pc, setlba
        mov     $ADJ2, r0
        jsr     pc, readsec
        bcs     rderr
        mov     $WCNT, r3
        jsr     pc, setlba
        mov     $ADJ3, r0
        jsr     pc, readsec
        bcs     rderr
        mov     $ADJ0, r0
        mov     $ADJ2, r1
        jsr     pc, cmpbuf
        mov     r2, bad3
        mov     $ADJ1, r0
        mov     $ADJ3, r1
        jsr     pc, cmpbuf
        add     r2, bad3
        / one more write of the sector 0 with the interrupt enabled: INT and the card busy bit at the first interrupt
        clr     ix
        jsr     pc, mkpat
        clr     icnt
        clr     ifl
        clr     ifh
        mov     $0300, *$CSR            / clear INT, IE = 1
        clr     r3
        jsr     pc, setlba
        mov     $PAT, r0
        jsr     pc, wrstart
        jsr     pc, psw0
13:     tst     icnt
        bne     14f
        wait
        br      13b
14:     jsr     pc, psw7
        jsr     pc, wrwait
        bcs     wrerr
        mov     *$CSR, icsr
        mov     $0200, *$CSR            / IE = 0 again
        jsr     pc, readbk
        mov     r2, bad4
        / the restore: the saved content goes back
restore:clr     ix
        clr     bad5
20:     jsr     pc, bufof
        mov     r0, -(sp)
        mov     ix, r3
        jsr     pc, setlba
        mov     (sp)+, r0
        jsr     pc, wrstart
        jsr     pc, wrwait
        bcs     wrerr2
        mov     ix, r3
        jsr     pc, setlba
        mov     $RB, r0
        jsr     pc, readsec
        bcs     rderr
        jsr     pc, bufof
        mov     $RB, r1
        jsr     pc, cmpbuf
        add     r2, bad5
        inc     ix
        cmp     ix, $WCNT
        blo     20b
        / the report
        mov     $w1m, r0
        jsr     pc, puts
        mov     f1h, r0
        jsr     pc, pv
        mov     f1c, r0
        jsr     pc, pv
        mov     fpl, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $wrm, r0
        jsr     pc, puts
        mov     bad1, r0
        jsr     pc, pv
        mov     bad2, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $adjm, r0
        jsr     pc, puts
        mov     bad3, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $irqm, r0
        jsr     pc, puts
        mov     icnt, r0
        jsr     pc, pv
        mov     ifl, r0
        jsr     pc, pv
        mov     ifh, r0
        jsr     pc, pv
        mov     icsr, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $irqvm, r0
        jsr     pc, puts
        mov     bad4, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $restm, r0
        jsr     pc, puts
        mov     bad5, r0
        jsr     pc, put16
        jsr     pc, crlf
        tst     bad1
        bne     9f
        tst     bad2
        bne     9f
        tst     bad3
        bne     9f
        tst     bad4
        bne     9f
        tst     bad5
        bne     9f
        tst     icnt
        beq     9f
        mov     $okmsg, r0
        jsr     pc, puts
hwo4:   br      hwo4
9:      mov     $failm, r0
        jsr     pc, puts
hwf5:   br      hwf5
        / an error of the controller or the card: try the restore, then report
rderr:  mov     $rdem, r0
        jsr     pc, puts
        jmp     hwr3
wrerr:  mov     $wrem, r0
        jsr     pc, puts
        inc     bad1
        jmp     restore
wrerr2: mov     $wrem, r0
        jsr     pc, puts
hwr3:   br      hwr3
        .else
rderr:  mov     $rdem, r0
        jsr     pc, puts
hwr3:   br      hwr3
        .endif

/ pv: the number in r0, then a blank
pv:     jsr     pc, put16
        mov     $040, r3
        jsr     pc, putc
        rts     pc

/ setlba: lbal:lbah = WLBA + r3 (r3 signed)
setlba: mov     $WLBAL, lbal
        mov     $WLBAH, lbah
        add     r3, lbal
        adc     lbah
        tst     r3
        bpl     1f
        dec     lbah
1:      rts     pc

/ bufof: r0 = SAVE + ix * 512
bufof:  mov     ix, r0
        swab    r0
        asl     r0
        add     $SAVE, r0
        rts     pc

/ orbuf: r1 = the OR of the 256 words at r0
orbuf:  clr     r1
        mov     $0400, r5
1:      bis     (r0)+, r1
        dec     r5
        bne     1b
        rts     pc

/ cmpbuf: r2 = the number of different words of the 256 at r0 and r1
cmpbuf: clr     r2
        mov     $0400, r5
1:      cmp     (r0)+, (r1)+
        beq     2f
        inc     r2
2:      dec     r5
        bne     1b
        rts     pc

/ mkpat: PAT = a pattern of the sector ix (it differs per sector)
mkpat:  mov     $012345, r4
        mov     ix, r1
1:      tst     r1
        beq     2f
        add     $0111, r4
        dec     r1
        br      1b
2:      mov     $PAT, r3
        mov     $0400, r5
        clr     r2
3:      add     $0405, r4
        add     r2, r4
        mov     r4, (r3)+
        inc     r2
        dec     r5
        bne     3b
        rts     pc

/ readbk: reads the sector ix into RB and compares it with PAT: r2 = the number of different words
readbk: mov     ix, r3
        jsr     pc, setlba
        mov     $RB, r0
        jsr     pc, readsec
        bcc     1f
        jmp     rderr
1:      mov     $PAT, r0
        mov     $RB, r1
        jsr     pc, cmpbuf
        rts     pc

/ wrstart: writes the 512 bytes at r0 to the sector lbal:lbah (CMD24); the transfer runs on after the return
wrstart:mov     r0, dst
        mov     lbal, r1
        mov     lbah, r2
        bit     $040000, ocrh           / CCS: block addressed, else the byte address (sector * 512)
        bne     2f
        mov     $011, r3
1:      asl     r1
        rol     r2
        dec     r3
        bne     1b
2:      mov     r1, wa1
        mov     r2, wa2
        mov     $0200, *$CMDR           / the pointers of the FIFO to 0 (bit 7), as wb_sdio_tb does
        clr     *$CMDR+2
        mov     dst, r3
        mov     $0200, r5               / 128 double words
3:      mov     (r3)+, r0               / the first byte of the card is the low byte of a word
        mov     (r3)+, r1
        swab    r0
        swab    r1
        mov     r1, *$FIFOA             / low half first
        mov     r0, *$FIFOA+2
        dec     r5
        bne     3b
        mov     wa1, *$ARGR
        mov     wa2, *$ARGR+2
        mov     $ERR+CMDB+R1+MEMB+02000+030, r0         / CMD24: WRITE (bit 10), MEM, R1
        mov     r0, *$CMDR
        mov     $02000, *$CMDR+2        / EXPECT_ACK (bit 26: the CRC token of the card); this write starts the command
        rts     pc

/ wrwait: waits for the end of the CMD24; w1l / w1h = CMD when the controller became idle, w1c = the CSR then, wpl = the polls until the card was released;
/ C is set after a timeout or an error (ERR, a transfer error)
wrwait: mov     $040, r3
0:      clr     r0
1:      mov     *$CMDR, r4
        bit     $064000, r4             / CMDBUSY, DMA, MEM
        beq     3f
        dec     r0
        bne     1b
        dec     r3
        bne     0b
        sec
        rts     pc
3:      mov     *$CMDR+2, r5
        mov     r4, w1l
        mov     r5, w1h
        mov     *$CSR, w1c
        clr     r2
        mov     $040, r3
4:      clr     r1
5:      mov     *$CMDR, r4
        mov     *$CMDR+2, r5
        bit     $020, r5                / CARDBUSY
        beq     7f
        inc     r2
        dec     r1
        bne     5b
        dec     r3
        bne     4b
        sec
        rts     pc
7:      mov     r2, wpl
        bit     $ERR, r4
        bne     8f
        bit     $0100, r5               / a transfer error
        bne     8f
        clc
        rts     pc
8:      sec
        rts     pc

/ psw0 / psw7: the PSW priority 0 / 7 by an RTI (the PSW is not on the bus of every CPU); clobbers r3
psw0:   mov     (sp)+, r3
        clr     -(sp)
        mov     r3, -(sp)
        rti
psw7:   mov     (sp)+, r3
        mov     $0340, -(sp)
        mov     r3, -(sp)
        rti

isr:    tst     icnt
        bne     1f
        mov     *$CMDR, ifl             / the first interrupt: CMD (low half first); the main program waits, it is not inside a 32 bit access
        mov     *$CMDR+2, ifh
1:      inc     icnt
        mov     $0300, *$CSR            / clear INT, keep IE; a MOV: a read-modify-write would clear a new INT
        rti

ix:     .word   0
nonz:   .word   0
bad1:   .word   0
bad2:   .word   0
bad3:   .word   0
bad4:   .word   0
bad5:   .word   0
icnt:   .word   0
ifl:    .word   0
ifh:    .word   0
icsr:   .word   0
w1l:    .word   0
w1h:    .word   0
w1c:    .word   0
wpl:    .word   0
f1h:    .word   0
f1c:    .word   0
fpl:    .word   0
wa1:    .word   0
wa2:    .word   0
banner: .byte   015, 012
        .asciz  "SD write test"
scrm:   .byte   015, 012
        .asciz  "SCRATCH "
probem: .byte   015, 012
        .asciz  "PROBE OK (nothing written)"
        .byte   015, 012, 0
nonzm:  .byte   015, 012
        .asciz  "NOT EMPTY: nothing written"
        .byte   015, 012, 0
w1m:    .byte   015, 012
        .asciz  "W1 "
wrm:    .asciz  "WR "
adjm:   .asciz  "ADJ "
irqm:   .asciz  "IRQ "
irqvm:  .asciz  "IRQV "
restm:  .asciz  "REST "
rdem:   .byte   015, 012
        .asciz  "FAIL RD ERR"
        .byte   015, 012, 0
wrem:   .byte   015, 012
        .asciz  "FAIL WR ERR"
        .byte   015, 012, 0
failm:  .byte   015, 012
        .asciz  "FAIL WR"
        .byte   015, 012, 0
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
        .even

        .include "sdlib.s"
