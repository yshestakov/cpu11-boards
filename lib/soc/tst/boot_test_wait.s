/ SPDX-License-Identifier: MIT
# Variant of boot_test.s that ends in WAIT instead of BR . (for the t11, see docs/bootloader.md).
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
stop:   wait                    # no bus activity: the t11 model restarts safely from here
msg:    .ascii "LOADED\r\n"
        .byte 0
        .even
