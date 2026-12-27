/ SPDX-License-Identifier: MIT
/ sdirq - the interrupt of wb_sdio (vector 0200, BR5, XIRQ of wb_soc; docs/sdcard.md): RAM image of the Tang Nano 9K targets <cpu>_psram_sd_irq_<MHz> (built by build_sd_nano.sh with --defsym IRQ=1).
/ The card is initialised by polling (the PSW priority is 7 then), the rest runs with an interrupt handler at 0200 (PSW 0240: BR5 and below are masked inside it).
/ The interrupt goes through the CSR of wb_sdio (register 15, CSR below: bit 7 INT, bit 6 IE, both 0 after the reset; the handler clears INT by writing 1 to it).
/ Tests (console output, every count is a 16 bit hex number):
/   GATE  IE = 0: a CMD17 at the PSW priority 0 gives no interrupt (counter 0000), the bit INT of the CSR is set (0080)
/   MASK  a CMD17 with the PSW priority 7: the request must stay pending (counter 0000), the command ends (polled); then the PSW goes to 0: the interrupt is taken at once (counter 0001)
/   WAIT  a CMD17 with the PSW priority 0 and WAIT: the interrupt ends the WAIT, the handler counts it; the number of interrupts of the whole command is printed (at least 0001)
/   POLL  the CMD17 of readsec at priority 0 (the library polls): the handler counts the interrupt too
/   ERR   a CMD13 with the RCA 0 (no card has it: no answer, timeout) sets ERR: the CSR reads 0240 (INT + ERR, IE = 0, printed 00A0), bit 15 of CMD is set, a CSR write does
/         not clear ERR, a good command (its word carries the ERR bit) does
/   INIT  IE is set, then the RESET instruction (INIT of the CPU): the CSR reads 0000
/ then "OK" if GATE gave 0000 / 0080, MASK 0000 / 0001, WAIT at least 1, POLL at least 1, ERR as above and INIT 0000, else "FAIL IRQ".
        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $start, *$024           / sdvec made every vector an RTI: the start vector of vm3, lsi, f11 and am4 (read again at a warm reset, the image is copied only after the power-up) must stay
        mov     $0340, *$026
        mov     $banner, r0
        jsr     pc, puts
        .ifndef PHYINIT
        PHYINIT = 0374
        .endif
        mov     $PHYINIT, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        CSR     = SD + 074              / the control and status word of the bridge: INT 0200, IE 0100
        mov     $isr, *$0200
        mov     $0240, *$0202
        clr     *$ARGR                  / block 0, the card is block addressed (CCS)
        clr     *$ARGR+2
        / GATE: IE = 0 (the reset state): no interrupt at the priority 0, INT is set
        mov     $0200, *$CSR            / clear INT (the init commands set it), IE stays 0
        clr     icnt
        jsr     pc, psw0
        mov     $ERR+CMDB+R1+MEMB+021, r0
        clr     r1
        clr     r2
        jsr     pc, cmd
        jsr     pc, drain
        nop
        nop
        mov     icnt, gate1             / 0000 expected: IE = 0
        mov     *$CSR, gate2            / 0080 expected: INT without IE
        jsr     pc, psw7
        / MASK: the command with the priority 7
        mov     $0300, *$CSR            / clear INT and set IE: from here the controller interrupts
        clr     icnt
        mov     $ERR+CMDB+R1+MEMB+021, r0
        clr     r1
        clr     r2
        jsr     pc, cmd
        mov     icnt, mask1             / 0000 expected: the handler cannot run at the priority 7
        jsr     pc, drain
        jsr     pc, psw0
        nop
        nop
        mov     icnt, mask2             / 0001: the request that waited
        / WAIT: the command with the priority 0, the CPU sleeps
        clr     icnt
        mov     $ERR+CMDB+R1+MEMB+021, r0
        clr     r1
        clr     r2
        mov     r1, *$ARGR
        mov     r2, *$ARGR+2
        mov     r0, *$CMDR
        clr     *$CMDR+2
        clr     r4
1:      tst     icnt
        bne     2f
        wait
        br      1b
2:      mov     icnt, wait1
        jsr     pc, wbusy
        jsr     pc, drain
        mov     icnt, wait2
        / POLL
        clr     icnt
        clr     lbal
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        mov     icnt, poll1
        / ERR: the controller error shows in the CSR (bit 5, read only, the level of bit 15 of CMD)
        jsr     pc, psw7
        mov     $0200, *$CSR            / clear INT, IE = 0: this test is polled
        mov     $ERR+CMDB+R1+015, r0    / CMD13 with the RCA 0: the card ignores it, the controller times out
        clr     r1
        clr     r2
        jsr     pc, cmd
        mov     *$CSR, err1             / 0240: INT and ERR
        mov     *$CMDR, err2            / bit 15 (ERR) of the CMD word
        clr     *$CSR                   / a write to the CSR must not clear ERR (and IE stays 0)
        mov     *$CSR, err3             / ERR still set
        clr     lbal
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec             / a good command: its word carries the ERR bit, which clears the error
        mov     *$CSR, err4             / ERR clear
        / INIT: the RESET instruction clears IE and INT (INIT of the CPU)
        jsr     pc, psw7
        mov     $0100, *$CSR
        reset
        mov     *$CSR, init1            / 0000 expected
        mov     $gatem, r0
        jsr     pc, puts
        mov     gate1, r0
        jsr     pc, put16
        mov     $040, r3
        jsr     pc, putc
        mov     gate2, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $maskm, r0
        jsr     pc, puts
        mov     mask1, r0
        jsr     pc, put16
        mov     $040, r3
        jsr     pc, putc
        mov     mask2, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $waitm, r0
        jsr     pc, puts
        mov     wait1, r0
        jsr     pc, put16
        mov     $040, r3
        jsr     pc, putc
        mov     wait2, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $pollm, r0
        jsr     pc, puts
        mov     poll1, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $errm, r0
        jsr     pc, puts
        mov     err1, r0
        jsr     pc, put16
        mov     $040, r3
        jsr     pc, putc
        mov     err2, r0
        jsr     pc, put16
        mov     $040, r3
        jsr     pc, putc
        mov     err3, r0
        jsr     pc, put16
        mov     $040, r3
        jsr     pc, putc
        mov     err4, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $initm, r0
        jsr     pc, puts
        mov     init1, r0
        jsr     pc, put16
        jsr     pc, crlf
        tst     gate1
        bne     9f
        cmp     gate2, $0200
        bne     9f
        tst     init1
        bne     9f
        tst     mask1
        bne     9f
        cmp     mask2, $1
        blo     9f
        tst     wait1
        beq     9f
        tst     poll1
        beq     9f
        cmp     err1, $0240
        bne     9f
        bit     $0100000, err2
        beq     9f
        bit     $040, err3
        beq     9f
        bit     $040, err4
        bne     9f
        mov     $okmsg, r0
        jsr     pc, puts
halt1:  br      halt1
9:      mov     $irqfail, r0
        jsr     pc, puts
halt3:  br      halt3

/ psw0 / psw7: the PSW priority 0 / 7 by an RTI (the PSW is not on the bus of every CPU); clobbers r3
psw0:   mov     (sp)+, r3
        clr     -(sp)
        mov     r3, -(sp)
        rti
psw7:   mov     (sp)+, r3
        mov     $0340, -(sp)
        mov     r3, -(sp)
        rti

/ the pending request of the polled commands: the vector 0200 is taken at the priority 0 only, take it here
ack0:   jsr     pc, psw0
        nop
        nop
        jsr     pc, psw7
        rts     pc

/ drain: empties FIFOA (the 512 bytes of the block)
drain:  mov     $0200, r5
1:      mov     *$FIFOA, r1
        mov     *$FIFOA+2, r0
        dec     r5
        bne     1b
        rts     pc

isr:    inc     icnt
        mov     $0300, *$CSR            / clear INT (write 1), keep IE; a MOV, not BIC: the read-modify-write would clear a new INT
        rti

        BUF     = 020000
icnt:   .word   0
gate1:  .word   0
gate2:  .word   0
init1:  .word   0
mask1:  .word   0
mask2:  .word   0
wait1:  .word   0
wait2:  .word   0
poll1:  .word   0
err1:   .word   0
err2:   .word   0
err3:   .word   0
err4:   .word   0
banner: .byte   015, 012
        .asciz  "SD interrupt"
gatem:  .byte   015, 012
        .asciz  "GATE "
maskm:  .asciz  "MASK "
initm:  .asciz  "INIT "
waitm:  .asciz  "WAIT "
pollm:  .asciz  "POLL "
errm:   .asciz  "ERR "
irqfail:.byte   015, 012
        .asciz  "FAIL IRQ"
        .byte   015, 012, 0
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
        .even

        .include "sdlib.s"
