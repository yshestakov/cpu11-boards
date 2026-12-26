/ SPDX-License-Identifier: MIT
/ rt11ls - lists the files of an RT-11 volume on the SD card (docs/sdcard.md, docs/board-qa7.md); read-only, nothing is written to the card. The volume starts at block 0 of the card:
/ block 1 is the home block (volume ID at 0730, system ID at 0760, the first directory segment at the word 0724), the directory is a chain of segments of 2 blocks, 512 words each:
/ a header of 5 words (the number of segments, the next segment (0: the last), the highest segment in use, the bytes of extra data per entry, the block where the files of the segment begin)
/ and the entries of 7 words + the extra bytes: status, file name (2 words RAD50), type (RAD50), length in blocks, job/channel, creation date. Status 004000 ends the segment, 002000 a permanent file,
/ 001000 an empty area, 000400 a tentative file.
/ Output: the volume, a line "<name>.<type> <blocks> <first block> <dd-mm-yyyy>" for each file ("<UNUSED>" for the empty areas) and the totals. Loaded from a tape by the boot ROM, start address 01000.

        SEG     = 030000                / a directory segment (1024 bytes) or the home block
        DIV     = 4                     / the SD clock divider after the initialisation

        .text
        . = 01000
start:  mov     $01000, sp
        jsr     pc, sdvec
        mov     $banner, r0
        jsr     pc, puts
        mov     $0374, r0
        jsr     pc, setphy
        jsr     pc, sdinit
        mov     $DIV, r0
        jsr     pc, setphy

        / the home block
        mov     $1, lbal
        clr     lbah
        mov     $SEG, r0
        jsr     pc, readsec
        bcc     1f
        jsr     pc, dbg
        jmp     fail
1:      mov     $volmsg, r0
        jsr     pc, puts
        mov     $SEG+0730, r4
        jsr     pc, text12
        mov     $sysmsg, r0
        jsr     pc, puts
        mov     $SEG+0760, r4
        jsr     pc, text12
        mov     SEG+0724, r0            / the first block of the directory
        mov     r0, blk
        mov     r0, dir0
        jsr     pc, put16
        jsr     pc, crlf
        mov     $1, segn
        clr     nfiles
        clr     nused
        clr     nfree

        / the segments
seg:    mov     blk, lbal
        clr     lbah
        mov     $SEG, r0
        jsr     pc, readsec
        bcc     1f
        jsr     pc, dbg
        jmp     fail
1:      inc     lbal
        mov     $SEG+01000, r0
        jsr     pc, readsec
        bcc     2f
        jsr     pc, dbg
        jmp     fail
2:      mov     $segmsg, r0
        jsr     pc, puts
        mov     segn, r0
        jsr     pc, put16
        mov     SEG, r0                 / the number of segments of the directory
        jsr     pc, put16
        mov     SEG+2, r0
        jsr     pc, put16
        mov     SEG+010, r0
        jsr     pc, put16
        jsr     pc, crlf
        mov     SEG, r0                 / 1 .. 31 segments, else it is no directory
        beq     5f
        cmp     r0, $31
        blos    6f
5:      jmp     bad
6:
        mov     SEG+010, dblk           / the first block of the files of the segment
        mov     $SEG+012, r4
        mov     SEG+6, esz              / the size of an entry: 7 words + the extra bytes
        add     $016, esz

entry:  cmp     r4, $SEG+01770          / the end of the segment (no end marker): stop
        bhi     endseg
        mov     (r4), r0
        bit     $004000, r0             / the end of the segment
        bne     endseg
        bit     $001000, r0             / an empty area
        beq     1f
        mov     $unused, r0
        jsr     pc, puts
        inc     nfree
        br      2f
1:      bit     $002000, r0             / a permanent file
        bne     3f
        mov     $tent, r0               / a tentative file (not closed)
        jsr     pc, puts
        br      2f
3:      inc     nfiles
        jsr     pc, pname
2:      mov     $sp2, r0
        jsr     pc, puts
        mov     010(r4), r1             / the length in blocks
        clr     r2
        jsr     pc, putdec
        mov     $sp2, r0
        jsr     pc, puts
        mov     dblk, r1                / the first block of the file
        clr     r2
        jsr     pc, putdec
        add     010(r4), dblk
        mov     (r4), r0
        bit     $002000, r0
        beq     4f
        mov     $sp2, r0
        jsr     pc, puts
        jsr     pc, pdate
        mov     010(r4), r0
        add     r0, nused
4:      jsr     pc, crlf
        add     esz, r4
        br      entry

endseg: mov     SEG+2, r0               / the next segment
        beq     done
        cmp     r0, SEG
        bhi     bad
        mov     r0, segn
        dec     r0                      / the block of the segment: the first directory block + 2 * (segment - 1)
        asl     r0
        add     dir0, r0
        mov     r0, blk
        jmp     seg

done:   mov     $totmsg, r0
        jsr     pc, puts
        mov     nfiles, r1
        clr     r2
        jsr     pc, putdec
        mov     $filesmsg, r0
        jsr     pc, puts
        mov     nused, r1
        clr     r2
        jsr     pc, putdec
        mov     $blkmsg, r0
        jsr     pc, puts
        mov     nfree, r1
        clr     r2
        jsr     pc, putdec
        mov     $freemsg, r0
        jsr     pc, puts
        mov     $okmsg, r0
        jsr     pc, puts
halt1:  br      halt1

bad:    mov     $badmsg, r0
        jsr     pc, puts
halt3:  br      halt3

/ text12: r4 = 12 characters, printed and a space after them; keeps r4
text12: mov     r4, -(sp)
        mov     $12, r1
1:      movb    (r4)+, r3
        jsr     pc, putc
        dec     r1
        bne     1b
        mov     $040, r3
        jsr     pc, putc
        mov     (sp)+, r4
        rts     pc

/ pname: r4 = the entry, prints NAME.TYPE (6 + 1 + 3 characters); keeps r4
pname:  mov     2(r4), r0
        jsr     pc, r50
        mov     4(r4), r0
        jsr     pc, r50
        mov     $056, r3
        jsr     pc, putc
        mov     6(r4), r0
        jmp     r50

/ r50: r0 = a RAD50 word, prints its 3 characters; clobbers r0 .. r3
r50:    clr     r2
1:      cmp     r0, $03100              / 40 * 40
        blo     2f
        sub     $03100, r0
        inc     r2
        br      1b
2:      movb    r50tab(r2), r3
        jsr     pc, putc
        clr     r2
3:      cmp     r0, $050                / 40
        blo     4f
        sub     $050, r0
        inc     r2
        br      3b
4:      movb    r50tab(r2), r3
        jsr     pc, putc
        movb    r50tab(r0), r3
        jmp     putc

/ pdate: prints the date of the entry r4 as day-month-year (word 014: age 15-14, month 13-10, day 9-5, year 4-0 + 1972); nothing for 0
pdate:  mov     014(r4), r0
        beq     9f
        mov     r0, datew
        mov     r0, r1                  / day
        mov     $5, r2
1:      asr     r1
        dec     r2
        bne     1b
        bic     $0177740, r1
        clr     r2
        jsr     pc, putdec
        mov     $055, r3
        jsr     pc, putc
        mov     datew, r1               / month
        mov     $10, r2
2:      asr     r1
        dec     r2
        bne     2b
        bic     $0177760, r1
        clr     r2
        jsr     pc, putdec
        mov     $055, r3
        jsr     pc, putc
        mov     datew, r1               / year
        bic     $0177740, r1
        add     $1972, r1
        clr     r2
        jsr     pc, putdec
9:      rts     pc

banner: .byte   015, 012
        .asciz  "RT-11 volume on the SD card"
volmsg: .byte   015, 012
        .asciz  "VOL "
sysmsg: .asciz  "SYS "
segmsg: .asciz  "SEG "
unused: .asciz  "<UNUSED>"
tent:   .asciz  "<TENTATIVE>"
sp2:    .asciz  "  "
totmsg: .byte   015, 012
        .asciz  "TOTAL "
filesmsg:.asciz " files, "
blkmsg: .asciz  " blocks, free areas "
freemsg:.byte   015, 012
        .asciz  ""
okmsg:  .byte   015, 012
        .asciz  "OK"
        .byte   015, 012, 0
badmsg: .byte   015, 012
        .asciz  "bad directory"
r50tab: .ascii  " ABCDEFGHIJKLMNOPQRSTUVWXYZ$.%0123456789"
        .even
blk:    .word   0
dir0:   .word   0
segn:   .word   0
dblk:   .word   0
esz:    .word   0
nfiles: .word   0
nused:  .word   0
nfree:  .word   0
datew:  .word   0

        .include "sdlib.s"
