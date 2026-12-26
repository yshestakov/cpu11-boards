/ SPDX-License-Identifier: MIT
# Test program for the PDP-11 bootstrap loader: print LOADED and the stop mark '@' on the console.
# Assembled by build_boot_test.py for the address where the bootstrap loader puts it
# (the immediate operands make the size independent of the address).
        .text
start:  mov $msg, r0
loop:   movb (r0)+, r1
        beq done
wait:   tstb *$0177564          # console transmitter ready?
        bpl wait
        movb r1, *$0177566      # console data
        br loop
done:   tstb *$0177564
        bpl done
        movb $0100, *$0177566   # '@' - the end mark of the test benches
stop:   br stop
msg:    .ascii "LOADED\r\n"
        .byte 0
        .even
