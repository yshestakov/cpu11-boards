/ SPDX-License-Identifier: MIT
/ sdfat.s - FAT12 on the SD card, for sdls.s and sdget.s (include it before sdlib.s; the program defines BUF = a sector buffer of 512 bytes)
/
/ mount      reads the MBR (block 0) and the boot sector of the first partition, sets the geometry of the volume: spc (sectors per cluster), the first sector of the FATs
/            (fatl:fath), of the root directory (rootl:rooth, rsec sectors, rootent entries) and of the data area (datal:datah, the cluster 2); prints one line
/ clus2lba   r0 = a cluster (2 and up): lbal:lbah = its first sector
/ fatnext    r0 = a cluster: the next one of the chain in r0 (0xFF8 and up: the end); reads two sectors of the FAT into FATBUF
/ chainlen   r0 = the first cluster: the number of clusters of the chain
/ getw       r0 = the address of a little endian 16 bit number, odd or even: the number in r0

        FATBUF  = 022000                / two sectors of the FAT

mount:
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
        mov     rootl, datal            / the first sector of the data area (cluster 2): after the root directory
        mov     rooth, datah
        add     rsec, datal
        adc     datah
        mov     partl, fatl             / the first FAT
        mov     parth, fath
        add     reserved, fatl
        adc     fath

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

        rts     pc

/ clus2lba: r0 = a cluster number (2 and up); lbal:lbah = its first sector
clus2lba:
        mov     datal, lbal
        mov     datah, lbah
        sub     $2, r0
        beq     2f
1:      add     spc, lbal
        adc     lbah
        dec     r0
        bne     1b
2:      rts     pc

/ fatnext: r0 = a cluster; returns the next cluster of the chain (12 bit FAT entry at the byte n + n / 2) in r0
fatnext:
        mov     r0, fcl
        mov     r0, r1
        clc
        ror     r1
        add     r0, r1                  / the byte offset in the FAT
        mov     r1, r3
        bic     $0177000, r3
        mov     r3, foff                / the offset in the sector
        mov     r1, r2
        swab    r2
        bic     $0177400, r2
        clc
        ror     r2                      / the sector of the FAT
        mov     fatl, lbal
        mov     fath, lbah
        add     r2, lbal
        adc     lbah
        mov     $FATBUF, r0             / two sectors: the entry may cross the end of a sector
        jsr     pc, readsec
        bcc     1f
        jmp     fail
1:      inc     lbal
        bne     2f
        inc     lbah
2:      mov     $FATBUF+01000, r0
        jsr     pc, readsec
        bcc     3f
        jmp     fail
3:      mov     $FATBUF, r0
        add     foff, r0
        jsr     pc, getw
        bit     $1, fcl                 / odd cluster: the upper 12 bits
        beq     4f
        asr     r0
        asr     r0
        asr     r0
        asr     r0
4:      bic     $0170000, r0
        rts     pc

/ chainlen: r0 = the first cluster of a file; returns the number of clusters of its chain in r0 (at most 07777), keeps lbal and lbah (the listing is reading with them)
chainlen:
        mov     lbal, -(sp)
        mov     lbah, -(sp)
        clr     cnt
1:      inc     cnt
        jsr     pc, fatnext
        cmp     r0, $07770              / 0xFF8: the end of the chain
        bhis    2f
        cmp     r0, $2
        blo     2f
        cmp     cnt, $07777
        blo     1b
2:      mov     cnt, r0
        mov     (sp)+, lbah
        mov     (sp)+, lbal
        rts     pc

/ getw: r0 = the address of a 16 bit number that may start at an odd address (little endian); returns it in r0, clobbers r1
getw:   movb    1(r0), r1
        bic     $0177400, r1
        swab    r1
        movb    (r0), r0
        bic     $0177400, r0
        bis     r1, r0
        rts     pc

badmsg: .byte   015, 012
        .asciz  "not 512 bytes per sector"
infomsg:.byte   015, 012
        .asciz  "PART "
clmsg:  .asciz  "SPC "
fatmsg: .asciz  "FATS "
rootmsg:.asciz  "ROOT "
        .even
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
datal:  .word   0
datah:  .word   0
fatl:   .word   0
fath:   .word   0
fcl:    .word   0
foff:   .word   0
cnt:    .word   0
        .even
