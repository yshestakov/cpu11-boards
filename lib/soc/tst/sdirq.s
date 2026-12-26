/ SPDX-License-Identifier: MIT
/ sdirq - the interrupt of wb_sdio (vector 0200, BR5, XIRQ of wb_soc; docs/sdcard.md): RAM image of the Tang Nano 9K targets <cpu>_psram_sd_irq_<MHz> (built by build_sd_nano.sh with --defsym IRQ=1).
/ The card is initialised by polling (the PSW priority is 7 then), the rest runs with an interrupt handler at 0200 (PSW 0240: BR5 and below are masked inside it).
/ Tests (console output, every count is a 16 bit hex number):
/   MASK  a CMD17 with the PSW priority 7: the request must stay pending (counter 0000), the command ends (polled); then the PSW goes to 0: the interrupt is taken at once (counter 0001)
/   WAIT  a CMD17 with the PSW priority 0 and WAIT: the interrupt ends the WAIT, the handler counts it; the number of interrupts of the whole command is printed (at least 0001)
/   POLL  the CMD17 of readsec at priority 0 (the library polls): the handler counts the interrupt too
/ then "OK" if MASK gave 0000 / 0001, WAIT at least 1 and POLL at least 1, else "FAIL IRQ".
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
        mov     $isr, *$0200
        mov     $0240, *$0202
        clr     *$ARGR                  / block 0, the card is block addressed (CCS)
        clr     *$ARGR+2
        / MASK: the command with the priority 7
        jsr     pc, psw7
        jsr     pc, ack0                / the pending request of the init commands (the card is not busy) is taken at once only at the priority 0: clear it below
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
        tst     mask1
        bne     9f
        cmp     mask2, $1
        blo     9f
        tst     wait1
        beq     9f
        tst     poll1
        beq     9f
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
        rti

        BUF     = 020000
icnt:   .word   0
mask1:  .word   0
mask2:  .word   0
wait1:  .word   0
wait2:  .word   0
poll1:  .word   0
banner: .byte   015, 012
        .asciz  "SD interrupt"
maskm:  .byte   015, 012
        .asciz  "MASK "
waitm:  .asciz  "WAIT "
pollm:  .asciz  "POLL "
irqfail:.byte   015, 012
        .asciz  "FAIL IRQ"
        .byte   015, 012, 0
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
        .even

        .include "sdlib.s"
