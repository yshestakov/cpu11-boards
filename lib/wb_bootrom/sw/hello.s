/ SPDX-License-Identifier: MIT
/ hello - the test program of the boot ROM tests: prints LOADED CR LF @ on the console (the SoC UART, 177564/177566) and stops in a loop.
/ Linked at 0400 (ld takes -Ttext in hex: 0x100), loaded from a .lda tape by the absolute loader (mkhello.py makes the tape).

        XCSR    = 0177564
        XBUF    = 0177566

        .text
start:  mov     $msg, r1
1:      movb    (r1)+, r0
        beq     done
2:      tstb    *$XCSR
        bpl     2b
        movb    r0, *$XBUF
        br      1b
done:   br      done

msg:    .ascii  "LOADED\r\n@"
        .byte   0
