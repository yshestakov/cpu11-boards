/ SPDX-License-Identifier: MIT
/ sdls - the root directory of the FAT12 file system on the SD card of the DE0 (wb_sdio, docs/sdcard.md); loaded from a tape by the boot ROM, start address 01000. Read-only.
/
/ 1. the clock: block 0 is read at the default clock (divider 0xFC) as the reference, then again at the dividers of the table `speeds` (the SD clock falls with n, docs/sdcard.md); a divider passes if the 512 bytes are the same. The program prints "CK <n> <number of different words>" for each and keeps the fastest
/    divider that passed plus one step (the next slower divider of the table) as a margin; if none passed it goes back to the default.
/ 2. the MBR (block 0): the first partition (a block 0 without the signature 55AA, or a partition of type 0, means a boot sector in block 0); its boot sector (the BPB) gives
/    the sectors per cluster, the reserved sectors, the number of FATs, the number of root entries and the sectors per FAT; the root directory starts after the FATs.
/ 4. the subdirectories of the root: each directory that was found is listed after the root, by following its chain of clusters in the FAT (12 bit entries, 0xFF8 .. 0xFFF end the chain);
/    one level only, the entries are the same as in the root, with . and ..
/ 5. the files of DUMPMAX bytes or less (not the photos) are dumped in hex and ASCII after their line of the listing, following their chain of clusters.
/ 3. the root directory: for every entry that is in use the name, the extension and the size in bytes (decimal) or <DIR>; the volume label is shown as <VOL>, long file name entries
/    and deleted entries are skipped.

        BUF     = 020000                / a sector of the card
        BUF2    = 021000                / the reference copy of block 0
        BUF3    = 024000                / a sector of a file that is dumped
        DUMPMAX = 04000                 / files of this size (2048 bytes) or less are dumped

        .ifndef PHYINIT
        PHYINIT = 0374
        .endif
        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        mov     $PHYINIT, r0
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
9:      mov     $PHYINIT, r0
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

        / 2. the MBR and the BPB, the geometry of the volume (sdfat.s)
        jsr     pc, mount

        / 3. the root directory
        mov     rootl, lbal
        mov     rooth, lbah
        clr     done
        clr     nfiles
        mov     $1, rec                 / the directories are noted for the second pass
        mov     $dirtab, dtp
        clr     ndirs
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

        / 4. the subdirectories
        mov     $dirtab, dtp2           / rec stays set: the directories found in a subdirectory are appended and listed later
23:     cmp     dtp2, dtp
        bhis    26f
        jsr     pc, crlf
        mov     dtp2, r4
        mov     $013, r5                / the 11 characters of the name
24:     movb    (r4)+, r3
        jsr     pc, putc
        dec     r5
        bne     24b
        mov     $072, r3                / :
        jsr     pc, putc
        mov     dtp2, r0
        mov     014(r0), dcl            / the first cluster
        mov     dcl, r0
        jsr     pc, put16               / and the clusters of the chain follow in the listing
        jsr     pc, crlf
        clr     done
        jsr     pc, listdir
        add     $016, dtp2
        br      23b
26:     mov     $enddmsg, r0
        jsr     pc, puts
halt1:  br      halt1

/ listdir: the directory that starts at the cluster `dcl`: its entries, cluster after cluster along the chain of the FAT
listdir:
1:      mov     dcl, r0
        jsr     pc, clus2lba
        mov     spc, secn
2:      mov     $BUF, r0
        jsr     pc, readsec
        bcc     3f
        jmp     fail
3:      mov     $BUF, r4
        mov     $020, nent
4:      jsr     pc, entry
        tst     done
        bne     8f
        add     $040, r4
        dec     nent
        bne     4b
        inc     lbal
        bne     5f
        inc     lbah
5:      dec     secn
        bne     2b
        mov     dcl, r0
        jsr     pc, fatnext
        mov     r0, dcl
        cmp     r0, $07770              / 0xFF8: the end of the chain
        bhis    8f
        cmp     r0, $2
        blo     8f
        br      1b
8:      rts     pc

/ dumpfile: r0 = an entry of a file; if the file is small (DUMPMAX bytes or less) its contents in hex and ASCII, 16 bytes a line: the offset, the bytes, the characters; keeps lbal and lbah
dumpfile:
        mov     lbal, -(sp)
        mov     lbah, -(sp)
        tst     036(r0)                 / the size is 32 bits: the high word must be 0
        bne     9f
        mov     034(r0), dpr            / the bytes that are left
        beq     9f
        cmp     dpr, $DUMPMAX
        bhi     9f
        mov     032(r0), dcl2           / the first cluster
        beq     9f
        clr     doff
1:      mov     dcl2, r0
        jsr     pc, clus2lba
        mov     spc, dsec
2:      mov     $BUF3, r0
        jsr     pc, readsec
        bcc     3f
        jmp     fail
3:      mov     $01000, r0              / the bytes of this sector: 512 or what is left
        cmp     dpr, r0
        bhis    4f
        mov     dpr, r0
4:      sub     r0, dpr
        jsr     pc, dumpsec
        tst     dpr
        beq     9f
        inc     lbal
        bne     5f
        inc     lbah
5:      dec     dsec
        bne     2b
        mov     dcl2, r0                / the next cluster of the chain
        jsr     pc, fatnext
        mov     r0, dcl2
        cmp     r0, $07770
        bhis    9f
        cmp     r0, $2
        blo     9f
        br      1b
9:      mov     (sp)+, lbah
        mov     (sp)+, lbal
        rts     pc

/ dumpsec: r0 = the number of bytes (at most 512) of the sector at BUF3 to print, the offset in the file is `doff`
dumpsec:
        mov     r0, dn
        mov     $BUF3, r4
1:      tst     dn
        beq     9f
        mov     $020, r5                / this line: 16 bytes or what is left
        cmp     dn, r5
        bhis    2f
        mov     dn, r5
2:      mov     r5, lcount
        sub     r5, dn
        mov     doff, r0
        jsr     pc, put16
        mov     r4, r2                  / the bytes of the line
3:      movb    (r4)+, r0
        jsr     pc, put8
        dec     r5
        bne     3b
        mov     $020, r5                / the missing bytes of a short line
        sub     lcount, r5
        beq     5f
4:      mov     $040, r3
        jsr     pc, putc
        jsr     pc, putc
        jsr     pc, putc
        dec     r5
        bne     4b
5:      mov     $040, r3
        jsr     pc, putc
        mov     lcount, r5              / the characters
6:      movb    (r2)+, r3
        cmp     r3, $040
        blt     7f
        cmp     r3, $0177
        blo     8f
7:      mov     $056, r3                / .
8:      jsr     pc, putc
        dec     r5
        bne     6b
        jsr     pc, crlf
        add     lcount, doff
        br      1b
9:      rts     pc

/ chkfile: r0 = an entry of a file; prints the number of clusters of its chain and whether it is what the size needs
chkfile:
        mov     r0, -(sp)               / the entry
        mov     032(r0), r0             / the first cluster: follow the chain and count the clusters
        beq     8f                      / an empty file has none
        jsr     pc, chainlen
        mov     r0, nclus
        mov     $clustmsg, r0
        jsr     pc, puts
        mov     nclus, r1
        clr     r2
        jsr     pc, putdec
        mov     $clmsg2, r0
        jsr     pc, puts
        mov     (sp), r0                / the clusters that the size needs: (sectors + spc - 1) / spc, sectors = (size + 511) / 512
        mov     034(r0), r1
        mov     036(r0), r2
        add     $0777, r1
        adc     r2
        mov     r1, r0
        swab    r0
        bic     $0177400, r0
        clc
        ror     r0                      / the low word / 512
        swab    r2
        clc
        ror     r2                      / the high word * 128 (files of less than 16 MB)
        bis     r2, r0
        add     spc, r0
        dec     r0
        mov     spc, r1
7:      cmp     r1, $1
        beq     13f
        clc
        ror     r0
        clc
        ror     r1
        br      7b
13:     cmp     r0, nclus
        beq     12f
        mov     $badclmsg, r0
        jsr     pc, puts
        br      8f
12:     mov     $okmsg2, r0
        jsr     pc, puts
8:      tst     (sp)+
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
        tst     rec                     / the root: note the directories (not the volume label, not . and ..), 16 at most
        beq     10f
        bit     $020, attr
        beq     10f
        bit     $010, attr
        bne     10f
        cmpb    (r4), $056
        beq     10f
        cmp     ndirs, $020
        bhis    10f
        mov     dtp, r1
        mov     r4, r0
        mov     $013, r2
11:     movb    (r0)+, (r1)+
        dec     r2
        bne     11b
        clrb    (r1)+
        mov     032(r4), (r1)+          / the first cluster, offset 26
        mov     r1, dtp
        inc     ndirs
10:     mov     $010, r5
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
        mov     (sp), r0
        jsr     pc, chkfile             / the chain of clusters of the file against its size
8:      jsr     pc, crlf
        bit     $030, attr              / not a directory, not the volume label
        bne     9f
        mov     (sp), r0
        jsr     pc, dumpfile
9:      mov     (sp)+, r4
        rts     pc

banner: .byte   015, 012
        .asciz  "SD card, FAT12 root"
ckmsg:  .byte   015, 012
        .asciz  "CK "
errmsg: .asciz  "ERR"
usemsg: .asciz  "USE "
volmsg: .asciz  "<VOL>"
dirmsg: .asciz  "<DIR>"
endmsg: .byte   015, 012
        .asciz  "FILES "
clustmsg:.asciz "  "
clmsg2: .asciz " cl "
okmsg2: .asciz "ok"
badclmsg:.asciz "BAD"
enddmsg:.byte   015, 012
        .asciz  "END"
        .byte   015, 012, 0
        .even
        .ifdef  NANO
speeds: .word   2, 3, 4, 6, 010, 0               / the dividers count system clocks of 22.5 .. 49.5 MHz (see sdrawspeed.s)
        .else
speeds: .word   2, 3, 4, 6, 010, 014, 020, 0
        .endif
spp:    .word   0
best:   .word   0
nent:   .word   0
nfiles: .word   0
done:   .word   0
attr:   .word   0
dcl:    .word   0
secn:   .word   0
rec:    .word   0
ndirs:  .word   0
dtp:    .word   0
dtp2:   .word   0
nleft:  .word   0
nclus:  .word   0
dcl2:   .word   0
dsec:   .word   0
dpr:    .word   0
doff:   .word   0
dn:     .word   0
lcount: .word   0
dirtab: . = . + 0340                    / 16 directories: 11 characters of the name, a zero, the first cluster

        .include "sdfat.s"
        .include "sdlib.s"
