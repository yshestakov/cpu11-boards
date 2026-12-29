/ SPDX-License-Identifier: MIT
/ sdcopy - the copy engine of wb_sdio (COPY = 1, docs/wb-sdcopy.md) at the level of the registers; reads the card only. Runs on the SIMH model (tools/simh/README.md) and, with a
/ target <cpu>_psram_sd_rom_cp_22_5, on the board (not run there yet). Prints "A n B n ..." for the cases, 0000 is a pass, then "OK" or "FAIL":
/   A  CMD17 of the sector 0, the engine copies 128 double words from FIFOA to BUF; the CPU polls CPSTA meanwhile (PN = the polls of case A, must be > 1); CPSTA = DONE (040000); CPINT in the CSR;
/      the words are compared with the same sector read by the CPU (readsec). Result: 0 or 1 + the index of the first word that differs
/   B  one double word to the middle of a guard pattern: the two words are stored, the neighbours are not
/   C  interrupt: IE = 1, the end of the copy gives exactly one interrupt (vector 0200) with CPINT set; the ISR clears CPINT
/   D  GO while BUSY: ERR (CPSTA bit 13) with BUSY still set; the copy ends, DONE and ERR set; write 1 clears them (CPSTA = 0)
/   E  CPADR in the I/O page: no copy, ERR set, DONE not
/   F  RESET instruction during a copy: CPSTA = 0 and CPINT = 0 afterwards, and the engine writes nothing more (the last word of the block keeps its pattern)
        BUF     = 020000                / the copy
        BUF2    = 040000                / the same sector read by the CPU
        CSR     = SD + 074
        CPADRL  = SD + 060              / registers 12 .. 14: 17777460 ..
        CPADRH  = SD + 062
        CPCNT   = SD + 064
        CPCTL   = SD + 070
        CPSTA   = SD + 072
        .ifndef PHYINIT
        PHYINIT = 0374
        .endif
        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $start, *$024
        mov     $0340, *$026
        mov     $banner, r0
        jsr     pc, puts
        mov     $PHYINIT, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        bit     $040000, ocrh           / a block addressed card only
        bne     1f
        jmp     fail
1:      mov     $isr, *$0200
        mov     $0240, *$0202
        mov     $0200, *$CSR            / INT cleared, IE = 0
        clr     fails
        / A
        mov     $BUF, r0
        mov     $0200, r1
        jsr     pc, cpset
        jsr     pc, rdreq
        jsr     pc, cpgo
        jsr     pc, cpwait
        clr     rA
        cmp     *$CPSTA, $040000        / DONE only
        beq     2f
        mov     $1, rA
2:      bit     $020, *$CSR             / CPINT
        bne     3f
        bis     $2, rA
3:      mov     pn, pnA
        cmp     pn, $2                  / more than one poll: the copy ran while the CPU went on
        bhis    4f
        bis     $4, rA
4:      mov     $BUF2, r0
        clr     lbal
        clr     lbah
        jsr     pc, readsec
        mov     $BUF, r0
        mov     $BUF2, r1
        mov     $0400, r2
        jsr     pc, cmpw
        tst     r0
        beq     5f
        add     $010, r0
        bis     r0, rA
5:      mov     $0220, *$CSR            / clear CPINT
        bit     $020, *$CSR
        beq     6f
        bis     $4000, rA
6:      mov     $060000, *$CPSTA+0      / clear DONE
        / B
        mov     $BUF, r0
        mov     $BUF+2000, r2           / 4 words of guards (0125252) around the target
        mov     $010, r1
7:      mov     $0125252, (r2)+
        sob     r1, 7b
        mov     $BUF+2004, r0
        mov     $1, r1
        jsr     pc, cpset
        jsr     pc, rdreq
        jsr     pc, cpgo
        jsr     pc, cpwait
        clr     rB
        cmp     *$CPSTA, $040000
        beq     8f
        mov     $1, rB
8:      cmp     BUF+2000, $0125252
        bne     9f
        cmp     BUF+2002, $0125252
        bne     9f
        cmp     BUF+2010, $0125252
        beq     10f
9:      bis     $2, rB
10:     cmp     BUF+2004, BUF2          / the first two words of the sector: BUF2 holds it from A
        beq     11f
        bis     $4, rB
11:     cmp     BUF+2006, BUF2+2
        beq     12f
        bis     $4, rB
12:     mov     $0220, *$CSR            / INT and CPINT cleared, IE = 0: a stale INT with IE = 1 would be latched by wb_soc
        mov     $060000, *$CPSTA
        / C
        mov     $BUF, r0
        mov     $4, r1
        jsr     pc, cpset
        jsr     pc, rdreq
        clr     icnt
        mov     $0320, *$CSR            / IE = 1, INT and CPINT cleared
        jsr     pc, psw0                / the boot ROM starts the program at priority 7: the interrupt needs priority 0
        jsr     pc, cpgo
        jsr     pc, cpwait
        mov     $0144, r0
13:     sob     r0, 13b                 / the interrupt is taken between the instructions
        jsr     pc, psw7
        clr     rC
        cmp     icnt, $1
        beq     14f
        mov     $1, rC
14:     bit     $020, *$CSR             / the ISR cleared CPINT
        beq     15f
        bis     $2, rC
15:     mov     $0200, *$CSR            / IE = 0
        mov     $060000, *$CPSTA
        / D
        mov     $BUF, r0
        mov     $0200, r1
        jsr     pc, cpset
        jsr     pc, rdreq
        jsr     pc, cpgo
        mov     $1, *$CPCTL             / GO while BUSY
        clr     rD
        mov     *$CPSTA, r0
        cmp     r0, $0120000            / BUSY and ERR
        beq     16f
        mov     $1, rD
16:     jsr     pc, cpwait
        cmp     *$CPSTA, $060000        / DONE and ERR
        beq     17f
        bis     $2, rD
17:     mov     $060000, *$CPSTA        / write 1 clears
        tst     *$CPSTA
        beq     18f
        bis     $4, rD
18:     mov     $0220, *$CSR            / INT and CPINT cleared, IE = 0: a stale INT with IE = 1 would be latched by wb_soc
        / E
        mov     $0177000, *$CPADRL      / 17777000, the I/O page
        mov     $077, *$CPADRH
        mov     $1, *$CPCNT
        mov     $1, *$CPCTL
        jsr     pc, cpwait
        clr     rE
        cmp     *$CPSTA, $020000        / ERR only
        beq     19f
        mov     $1, rE
19:     mov     $060000, *$CPSTA
        mov     $0220, *$CSR            / INT and CPINT cleared, IE = 0: a stale INT with IE = 1 would be latched by wb_soc
        / F
        mov     $BUF, r2
        mov     $0400, r1
27:    mov     $0125252, (r2)+         / a pattern over the 512 bytes of the copy
        sob     r1, 27b
        mov     $BUF, r0
        mov     $0200, r1
        jsr     pc, cpset
        jsr     pc, rdreq
        jsr     pc, cpgo
        reset
        clr     rF
        tst     *$CPSTA
        beq     20f
        mov     $1, rF
20:     bit     $020, *$CSR
        beq     21f
        bis     $2, rF
21:     mov     $0777, r0
22:     sob     r0, 22b
        tst     *$CPSTA                 / and it stays stopped
        beq     23f
        bis     $4, rF
23:     cmp     BUF+0776, $0125252      / the last word of the block was not written: the engine stopped
        beq     25f
        bis     $010, rF
25:     mov     $anm, r0
        mov     rA, r1
        jsr     pc, pr
        mov     $bnm, r0
        mov     rB, r1
        jsr     pc, pr
        mov     $cnm, r0
        mov     rC, r1
        jsr     pc, pr
        mov     $dnm, r0
        mov     rD, r1
        jsr     pc, pr
        mov     $enm, r0
        mov     rE, r1
        jsr     pc, pr
        mov     $fnm, r0
        mov     rF, r1
        jsr     pc, pr
        mov     $pnm, r0
        jsr     pc, puts
        mov     pnA, r0
        jsr     pc, put16
        bis     rA, fails
        bis     rB, fails
        bis     rC, fails
        bis     rD, fails
        bis     rE, fails
        bis     rF, fails
        tst     fails
        bne     26f
        mov     $okmsg, r0
        jsr     pc, puts
hok:    br      hok
26:     mov     $failm, r0
        jsr     pc, puts
hfail:  br      hfail

/ cpset: r0 = the byte address (< 64 KB), r1 = the count of double words; FIFOA selected by cpgo
cpset:  mov     r0, *$CPADRL
        clr     *$CPADRH
        mov     r1, *$CPCNT
        rts     pc

/ rdreq: CMD17 of the sector 0 into FIFOA (the data stay in the FIFO: the engine takes them)
rdreq:  clr     r1
        clr     r2
        mov     $ERR+CMDB+R1+MEMB+021, r0
        jsr     pc, cmd
        bit     $ERR, r4
        bne     1f
        rts     pc
1:      jmp     fail

cpgo:   mov     $1, *$CPCTL             / GO, FIFOA
        rts     pc

/ cpwait: polls CPSTA while BUSY; pn = the number of polls (the CPU runs during the copy)
cpwait: clr     pn
1:      inc     pn
        tst     *$CPSTA
        bmi     1b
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

pr:     jsr     pc, puts                / r0 = the name, r1 = the code
        mov     r1, r0
        jsr     pc, put16
        rts     pc

/ psw0 / psw7: the PSW priority 0 / 7 by an RTI; clobbers r3
psw0:   mov     (sp)+, r3
        clr     -(sp)
        mov     r3, -(sp)
        rti
psw7:   mov     (sp)+, r3
        mov     $0340, -(sp)
        mov     r3, -(sp)
        rti

isr:    inc     icnt
        mov     $0120, *$CSR            / IE stays, CPINT cleared
        rti

icnt:   .word   0
pn:     .word   0
pnA:    .word   0
fails:  .word   0
rA:     .word   0
rB:     .word   0
rC:     .word   0
rD:     .word   0
rE:     .word   0
rF:     .word   0
banner: .byte   015, 012
        .asciz  "SD copy engine"
anm:    .byte   015, 012
        .asciz  "A "
bnm:    .byte   015, 012
        .asciz  "B "
cnm:    .byte   015, 012
        .asciz  "C "
dnm:    .byte   015, 012
        .asciz  "D "
enm:    .byte   015, 012
        .asciz  "E "
fnm:    .byte   015, 012
        .asciz  "F "
pnm:    .byte   015, 012
        .asciz  "PN "
failm:  .byte   015, 012
        .asciz  "FAIL"
        .byte   015, 012, 0
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
        .even

        .include "sdlib.s"
