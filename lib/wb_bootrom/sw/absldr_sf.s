/ SPDX-License-Identifier: MIT
/ absldr_sf - absldr (the absolute loader for .lda tapes, boot ROM wb_bootrom 0173000) with the SPI flash as the first tape, for the targets that have wb_spiflash
/ at SF (docs/flashboot.md, path B). Not for the boards without the flash reader: they keep absldr.s byte for byte.
/
/ The flash reader (wb_spiflash, sequential mode) has the register pair of the PC11 reader, SQCTL (status: bit 7 ready) and SQD (the byte), and an INC of the status
/ is harmless, so the loop that reads a byte is the one of the tape: only R5 differs. The loader first starts the flash stream at the offset 0 and looks for the two magic
/ bytes 'S' 'F'; then the .lda tape follows (leader, blocks, the end block with the start address). A blank chip (FF), another magic or a bad checksum of a block
/ makes the loader stop the stream and start again from the paper tape reader (PRS 177550), as absldr does. A bad checksum on the tape halts, as before.
/ The flash stream is stopped (SQCTL bit 6) before the program is started.
/ Recovery of a bad image with a valid magic and no way out: a skip button (not wired yet) or erasing the magic.
/
/ Reads the tape from the PC11 reader (PRS 177550, PRB 177552) and loads the blocks of the DEC absolute format:
/
/     001 000  count(2)  address(2)  data (count - 6 bytes)  checksum(1)       the sum of all the bytes of a block is 0 (mod 256)
/
/ A block with no data (count = 6) ends the tape: its address is the start address of the program. An even address is jumped
/ to, an odd one (and a checksum error) stops the CPU with HALT. Zero bytes between the blocks (the leader) are skipped.
/
/ The loader does not modify itself, does not use the stack (the SP is not set at the start of a CPU), does not use memory
/ and has no absolute addresses but the reader: the code may be in a ROM at any address. R5 is the PRS, R4 the checksum,
/ R1 the load address, R2 the byte count, R0 the byte.
/ A read is started with INC @PRS (the PC11 starts a read when bit 0 is written, the done bit 7 comes back) as the
/ bootstrap loader of docs/bootloader.md does.

        PRS     = 0177550
        .ifndef SFR
        SFR     = 0177312               / SQCTL of wb_spiflash at the base 17777300 (ADRL SF+0, ADRH SF+2, SQCTL SF+012, SQD SF+014)
        .endif
        MAGIC1  = 0123                  / 'S'
        MAGIC2  = 0106                  / 'F'

        .macro  GETB                    / R0 = the next byte of the tape (0..377), the checksum is not touched
1:      inc     (r5)
2:      tstb    (r5)
        bpl     2b
        movb    2(r5), r0
        bic     $0177400, r0
        .endm

        .macro  GETSUM                  / R0 = the next byte, added to the checksum R4
        GETB
        add     r0, r4
        .endm

        .text
start:  mov     $SFR, r5
        clr     -012(r5)                / ADRL, ADRH = 0: the stream starts at the offset 0 of the flash
        clr     -010(r5)
        GETB                            / the first INC starts the stream
        cmp     r0, $MAGIC1
        bne     tape
        GETB
        cmp     r0, $MAGIC2
        beq     sync
tape:   mov     $0100, (r5)             / stop the flash stream (SQCTL bit 6 = 0100)
        mov     $PRS, r5
sync:   GETB                            / look for 001 000, the leader is zeros
        cmp     r0, $1
        bne     sync
        mov     $1, r4
        GETSUM
        tst     r0
        bne     sync                    / not a block start
        GETSUM                          / count
        mov     r0, r2
        GETSUM
        swab    r0
        bis     r0, r2
        GETSUM                          / address
        mov     r0, r1
        GETSUM
        swab    r0
        bis     r0, r1
        sub     $6, r2                  / the bytes of data
        beq     last
data:   GETSUM
        movb    r0, (r1)+
        dec     r2
        bne     data
        GETSUM                          / the checksum
        tstb    r4
        beq     sync
        br      bad                     / (the error and end code is after the vm2 pair, the first 0400 bytes are full)

/ The vm2 does not execute at its start address, it takes PC and PSW from there as from a vector. Its start address in the boot ROM is
/ 0173400 (cpu_adapt_vm2 rom_start_o), where the pair is: the loader (0173000, the base of the ROM) and PSW 0340.
        . = 0400
        .word   0173000, 0340

/ after the pair: the error exit and the end block
bad:    cmp     r5, $PRS
        beq     halted
        br      tape                    / the flash: stop it and go to the tape
halted: halt
        br      halted
last:   GETSUM                          / the end block: the checksum, then the start
        tstb    r4
        bne     bad
        bit     $1, r1
        bne     bad                     / odd: no autostart
        cmp     r5, $PRS
        beq     go
        mov     $0100, (r5)             / stop the flash stream (SQCTL bit 6)
go:     jmp     (r1)

