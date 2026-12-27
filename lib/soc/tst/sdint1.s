/ SPDX-License-Identifier: MIT
/ sdint1 - the interrupt request of wb_sdio is an EDGE that wb_soc latches (docs/sdcard.md): two cases that a model of the controller can get wrong (tools/simh/README.md); read only.
/   ONCE  IE = 1 and an ISR that never clears INT: two CMD17 at priority 0 give exactly ONE interrupt (INT stays set, there is no new rising edge of INT and IE): count 0001
/   SPUR  at priority 7 a CMD17 is done (the request is latched), then INT and IE are cleared by a CSR write, then the priority goes to 0: the latched request is still taken (a
/         "spurious" entry, count 0001), the handler of RT-11 must tolerate it
/ then "OK" if both counts are 0001, else "FAIL"; the numbers are printed as ONCE n SPUR n.
        BUF     = 020000
        CSR     = SD + 074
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
        mov     $isr, *$0200
        mov     $0240, *$0202
        / ONCE
        clr     icnt
        mov     $0300, *$CSR            / clear INT, IE = 1
        jsr     pc, psw0
        clr     lbal
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        mov     $BUF, r0
        jsr     pc, readsec
        jsr     pc, psw7
        mov     icnt, once
        mov     $0200, *$CSR            / IE = 0, INT cleared
        / SPUR
        clr     icnt
        jsr     pc, psw7
        mov     $0300, *$CSR
        mov     $BUF, r0
        jsr     pc, readsec             / polled at priority 7: the request is latched, not taken
        mov     icnt, pre
        mov     $0200, *$CSR            / INT and IE cleared: the latch stays
        jsr     pc, psw0
        nop
        nop
        jsr     pc, psw7
        mov     icnt, spur
        mov     $oncem, r0
        jsr     pc, puts
        mov     once, r0
        jsr     pc, put16
        mov     $spurm, r0
        jsr     pc, puts
        mov     spur, r0
        jsr     pc, put16
        mov     $prem, r0
        jsr     pc, puts
        mov     pre, r0
        jsr     pc, put16
        cmp     once, $1
        bne     9f
        cmp     spur, $1
        bne     9f
        tst     pre
        bne     9f
        mov     $okmsg, r0
        jsr     pc, puts
hok:    br      hok
9:      mov     $failm, r0
        jsr     pc, puts
hfail:  br      hfail

/ psw0 / psw7: the PSW priority 0 / 7 by an RTI; clobbers r3
psw0:   mov     (sp)+, r3
        clr     -(sp)
        mov     r3, -(sp)
        rti
psw7:   mov     (sp)+, r3
        mov     $0340, -(sp)
        mov     r3, -(sp)
        rti

isr:    inc     icnt                    / does NOT clear INT
        rti

icnt:   .word   0
once:   .word   0
spur:   .word   0
pre:    .word   0
banner: .byte   015, 012
        .asciz  "SD interrupt edge"
oncem:  .byte   015, 012
        .asciz  "ONCE "
spurm:  .asciz  "SPUR "
prem:   .asciz  "PRE "
failm:  .byte   015, 012
        .asciz  "FAIL"
        .byte   015, 012, 0
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
        .even

        .include "sdlib.s"
