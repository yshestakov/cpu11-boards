/ SPDX-License-Identifier: MIT
/ sdboot - boots RT-11 from the SD card (docs/rt11_sd.md, section 8; tape sdboot_nano.lda for the Tang Nano 9K targets <cpu>_psram_sd_rom_22_5, start 01000).
/ READS the card only. It does what a hardware bootstrap does for a disk:
/   1. card init (sdlib) and the run clock; the card must be block addressed (SDHC, SDXC: CCS): a smaller card is refused
/   2. sector 1 = the boot record: magic RT11SDBT, version 1, checksum 0, SIZE not 0 (rt11sd_map.py write)
/   3. block 0 of the system volume (LBA = START) to the addresses 0 .. 0777: the primary boot of SD.SYS (.DRBOT)
/   4. R0 = 0 (the unit), R1:R2 = START (low word first), the CSR cleared (INT, IE = 0), jump to 0
/ Console: "SD boot", the card line of sdinit, "BOOT START hi lo size", then the monitor; or "NO BOOT RECORD" / "NOT CCS" / "READ ERR" and a halt.
        BUF     = 030000
        CSR     = 0177474
        .ifndef PHYINIT
        PHYINIT = 0374
        .endif
        .text
        . = 01000
start:  mov     $0100000, sp            / above the code and the buffer: the copy to 0 .. 0777 and the secondary boot (1000 ..) must not hit the stack
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        mov     $PHYINIT, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        bit     $040000, ocrh           / CCS: block addressed; the primary boot of SD.SYS does not convert block numbers to byte addresses
        bne     1f
        mov     $nccsm, r0
        jsr     pc, puts
hnc:    br      hnc
1:      mov     $2, r0                  / the run clock of SD.SYS (SDDV1): 2, the fastest
        jsr     pc, setphy
        mov     $1, lbal                / sector 1: the boot record
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     2f
        jmp     rderr
2:      mov     $magic, r1              / the magic RT11SDBT
        mov     $BUF, r2
        mov     $4, r3
3:      cmp     (r1)+, (r2)+
        bne     nrec
        dec     r3
        bne     3b
        mov     $BUF, r2                / the checksum: 11 words add up to 0
        mov     $013, r3
        clr     r4
4:      add     (r2)+, r4
        dec     r3
        bne     4b
        tst     r4
        bne     nrec
        cmp     BUF+010, $1             / version 1
        bne     nrec
        mov     BUF+020, sizew          / SIZE
        beq     nrec
        mov     BUF+014, lbal           / START
        mov     BUF+016, lbah
        mov     lbal, startl
        mov     lbah, starth
        mov     $bootm, r0
        jsr     pc, puts
        mov     starth, r0
        jsr     pc, put16
        mov     $040, r3
        jsr     pc, putc
        mov     startl, r0
        jsr     pc, put16
        mov     $040, r3
        jsr     pc, putc
        mov     sizew, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $BUF, r0                / block 0 of the volume
        jsr     pc, readsec
        bcc     5f
        jmp     rderr
5:      mov     $0200, *$CSR            / INT cleared, IE = 0: the monitor must not get an old request
        clr     r1                      / from here on the vectors and the stack are the boot block's
        mov     $BUF, r0
        mov     $0400, r2
6:      mov     (r0)+, (r1)+
        dec     r2
        bne     6b
        clr     r0                      / the unit
        mov     startl, r1
        mov     starth, r2
        clr     r3
        clr     r4
        clr     r5
        mov     $0340, -(sp)            / priority 7 and the entry 0 change together by an RTI: no interrupt
        clr     -(sp)                   / can use the vectors of the boot block before the monitor sets its own
        rti

nrec:   mov     $nrecm, r0
        jsr     pc, puts
hnr:    br      hnr
rderr:  mov     $rdem, r0
        jsr     pc, puts
hrd:    br      hrd

magic:  .ascii  "RT11SDBT"
startl: .word   0
starth: .word   0
sizew:  .word   0
banner: .byte   015, 012
        .asciz  "SD boot"
bootm:  .byte   015, 012
        .asciz  "BOOT "
nrecm:  .byte   015, 012
        .asciz  "NO BOOT RECORD"
        .byte   015, 012, 0
nccsm:  .byte   015, 012
        .asciz  "NOT CCS"
        .byte   015, 012, 0
rdem:   .byte   015, 012
        .asciz  "READ ERR"
        .byte   015, 012, 0
        .even

        .include "sdlib.s"
