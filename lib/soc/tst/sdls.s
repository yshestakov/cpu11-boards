/ sdls - the root directory of the FAT12 file system on the SD card of the DE0 (wb_sdio, docs/sdcard.md); loaded from a tape by the boot ROM, start address 01000. Read-only.
/
/ 1. the clock: block 0 is read at the default clock (divider 0xFC) as the reference, then again at the dividers of the table `speeds` (the SD clock is about the system clock / (2 * n):
/    n = 2 is 12.5 MHz at 50 MHz); a divider passes if the 512 bytes are the same. The program prints "CK <n> <number of different words>" for each and keeps the fastest
/    divider that passed plus one step (the next slower divider of the table) as a margin; if none passed it goes back to the default.
/ 2. the MBR (block 0): the first partition (a block 0 without the signature 55AA, or a partition of type 0, means a boot sector in block 0); its boot sector (the BPB) gives
/    the sectors per cluster, the reserved sectors, the number of FATs, the number of root entries and the sectors per FAT; the root directory starts after the FATs.
/ 3. the root directory: for every entry that is in use the name, the extension and the size in bytes (decimal) or <DIR>; the volume label is shown as <VOL>, long file name entries
/    and deleted entries are skipped.

        BUF     = 020000                / a sector of the card
        BUF2    = 021000                / the reference copy of block 0

        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        mov     $0374, r0
        jsr     pc, setphy
        jsr     pc, sdinit

        / 1. the clock
        clr     lbal
        clr     lbah
        mov     $BUF2, r0
        jsr     pc, readsec
        bcc     1f
        jsr     pc, dbg
        jmp     fail
1:      clr     best
        mov     $speeds, spp
2:      mov     *spp, r0                / 0 ends the table
        beq     9f
        jsr     pc, setphy
        mov     $ckmsg, r0
        jsr     pc, puts
        mov     curn, r0
        jsr     pc, put16
        clr     lbal
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     3f
        mov     $errmsg, r0             / "ERR": the card did not give the block
        jsr     pc, puts
        br      7f
3:      clr     r2                      / the number of different words
        mov     $BUF, r3
        mov     $BUF2, r4
        mov     $0400, r5
4:      cmp     (r3)+, (r4)+
        beq     5f
        inc     r2
5:      dec     r5
        bne     4b
        mov     r2, r0
        jsr     pc, put16
        tst     r2
        bne     7f
        tst     best
        bne     7f
        mov     spp, best               / the fastest divider that passed
7:      jsr     pc, crlf
        add     $2, spp
        br      2b
9:      mov     $0374, r0
        tst     best
        beq     10f
        mov     best, r0
        mov     2(r0), r0               / one step slower
        bne     10f
        mov     *best, r0               / it was the last one of the table
10:     jsr     pc, setphy
        mov     $usemsg, r0
        jsr     pc, puts
        mov     curn, r0
        jsr     pc, put16
        jsr     pc, crlf

        / 2. the MBR and the BPB
        clr     lbal
        clr     lbah
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     11f
        jmp     fail
11:     clr     partl
        clr     parth
        cmp     BUF+0776, $0125125      / the signature 55AA
        bne     13f
        movb    BUF+0702, r0            / the type of the first partition
        beq     13f
        mov     BUF+0706, partl         / its first sector
        mov     BUF+0710, parth
13:     mov     partl, lbal
        mov     partl+2, lbah           / parth
        mov     $BUF, r0
        jsr     pc, readsec
        bcc     14f
        jmp     fail
14:     mov     $BUF+013, r0            / bytes per sector: 512 only
        jsr     pc, getw
        cmp     r0, $01000
        beq     15f
        mov     $badmsg, r0
        jsr     pc, puts
halt3:  br      halt3
15:     movb    BUF+015, r0
        bic     $0177400, r0
        mov     r0, spc                 / sectors per cluster
        mov     $BUF+016, r0
        jsr     pc, getw
        mov     r0, reserved
        movb    BUF+020, r0
        bic     $0177400, r0
        mov     r0, nfats
        mov     $BUF+021, r0
        jsr     pc, getw
        mov     r0, rootent
        mov     $BUF+026, r0
        jsr     pc, getw
        mov     r0, spf
        movb    BUF+0702, r0            / FAT type of the volume label field: not used

        / the root directory: partition + reserved + nfats * spf
        mov     partl, rootl
        mov     parth, rooth
        add     reserved, rootl
        adc     rooth
        mov     nfats, r5
16:     add     spf, rootl
        adc     rooth
        dec     r5
        bne     16b
        mov     rootent, r0             / the sectors of the root directory: (entries + 15) / 16
        add     $017, r0
        clc
        ror     r0
        asr     r0
        asr     r0
        asr     r0
        mov     r0, rsec

        mov     $infomsg, r0
        jsr     pc, puts
        mov     parth, r0
        jsr     pc, put16
        mov     partl, r0
        jsr     pc, put16
        mov     $clmsg, r0
        jsr     pc, puts
        mov     spc, r0
        jsr     pc, put16
        mov     $fatmsg, r0
        jsr     pc, puts
        mov     nfats, r0
        jsr     pc, put16
        mov     spf, r0
        jsr     pc, put16
        mov     $rootmsg, r0
        jsr     pc, puts
        mov     rooth, r0
        jsr     pc, put16
        mov     rootl, r0
        jsr     pc, put16
        mov     rootent, r0
        jsr     pc, put16
        jsr     pc, crlf

        / 3. the root directory
        mov     rootl, lbal
        mov     rooth, lbah
        clr     done
        clr     nfiles
17:     mov     $BUF, r0
        jsr     pc, readsec
        bcc     18f
        jmp     fail
18:     mov     $BUF, r4
        mov     $020, nent
19:     jsr     pc, entry               / r4 points to the entry of 32 bytes
        tst     done
        bne     22f
        add     $040, r4
        dec     nent
        bne     19b
        inc     lbal                    / the next sector of the root directory
        bne     20f
        inc     lbah
20:     dec     rsec
        bne     17b
22:     mov     $endmsg, r0
        jsr     pc, puts
        mov     nfiles, r0
        jsr     pc, put16
        jsr     pc, crlf
halt1:  br      halt1

/ getw: r0 = the address of a 16 bit number that may start at an odd address (little endian); returns it in r0, clobbers r1
getw:   movb    1(r0), r1
        bic     $0177400, r1
        swab    r1
        movb    (r0), r0
        bic     $0177400, r0
        bis     r1, r0
        rts     pc

/ entry: r4 = an entry of the root directory; prints it if it is in use; sets `done` at the end of the directory; keeps r4
entry:  mov     r4, -(sp)
        tstb    (r4)
        bne     1f
        inc     done                    / 0: no more entries
        br      9f
1:      cmpb    (r4), $0345             / 0xE5: deleted
        beq     9f
        movb    013(r4), r0             / offset 11: the attributes (octal: this assembler reads 13 as decimal)
        bic     $0177400, r0
        mov     r0, attr
        cmp     r0, $017                / a long file name entry
        beq     9f
        inc     nfiles
        mov     $010, r5
2:      movb    (r4)+, r3
        jsr     pc, putc
        dec     r5
        bne     2b
        mov     $040, r3
        jsr     pc, putc
        mov     $3, r5
3:      movb    (r4)+, r3
        jsr     pc, putc
        dec     r5
        bne     3b
        mov     $040, r3
        jsr     pc, putc
        bit     $010, attr              / the volume label
        beq     4f
        mov     $volmsg, r0
        jsr     pc, puts
        br      8f
4:      bit     $020, attr              / a directory
        beq     5f
        mov     $dirmsg, r0
        jsr     pc, puts
        br      8f
5:      mov     (sp), r0
        mov     034(r0), r1             / the size, offset 28
        mov     036(r0), r2
        jsr     pc, putdec
8:      jsr     pc, crlf
9:      mov     (sp)+, r4
        rts     pc

banner: .byte   015, 012
        .asciz  "SD card, FAT12 root"
ckmsg:  .byte   015, 012
        .asciz  "CK "
errmsg: .asciz  "ERR"
usemsg: .asciz  "USE "
badmsg: .byte   015, 012
        .asciz  "not 512 bytes per sector"
infomsg:.byte   015, 012
        .asciz  "PART "
clmsg:  .asciz  "SPC "
fatmsg: .asciz  "FATS "
rootmsg:.asciz  "ROOT "
volmsg: .asciz  "<VOL>"
dirmsg: .asciz  "<DIR>"
endmsg: .byte   015, 012
        .asciz  "FILES "
        .even
speeds: .word   2, 3, 4, 6, 010, 014, 020, 0
spp:    .word   0
best:   .word   0
partl:  .word   0
parth:  .word   0
spc:    .word   0
reserved:.word  0
nfats:  .word   0
rootent:.word   0
spf:    .word   0
rootl:  .word   0
rooth:  .word   0
rsec:   .word   0
nent:   .word   0
nfiles: .word   0
done:   .word   0
attr:   .word   0

        .include "sdlib.s"
