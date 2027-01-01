#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""sdsrv_volume - RT-11 volume files and the boot record on an SD card that stays in the board, through the CPU-less bridge (docs/sdsrv.md).

The FPGA target has `wb_sdsrv` on channel 2 of the link (QA7: `vm2_ddr3_sd4_srv`); `cpu11_mux.py run ... --link-dir DIR` makes the PTY `DIR/ch2`.
The card is read with `tools/sdsrv.py` (the frames, the card initialisation) and the exFAT volume with `tools/rt11sd_map.py` (the same algorithm as SDSCAN):

    sdsrv_volume.py --dev DIR/ch2 scan                          the mapping SDn -> start sector, size, as `rt11sd_map.py scan` (read only)
    sdsrv_volume.py --dev DIR/ch2 show                          the boot record of sector 1 (read only)
    sdsrv_volume.py --dev DIR/ch2 alloc NAME.DSK BLOCKS --backup B --yes-write
                                                                give an EMPTY volume file of the root directory (size 0, as the files of RT11SDIO.INI are made) BLOCKS
                                                                contiguous blocks: the clusters are taken from the free ones, the bits of the allocation bitmap are set,
                                                                then the entry set of the file (first cluster, size, NoFatChain, the checksum) is written; the sectors
                                                                that change are saved in B first (the bitmap comes first, so an interrupted run leaves unreferenced
                                                                clusters, never a file over free ones)
    sdsrv_volume.py --dev DIR/ch2 put NAME.DSK FILE --backup B --yes-write
                                                                write FILE (an RT-11 volume image) into the first sectors of the volume file NAME.DSK of the card;
                                                                the sectors that are overwritten are saved in B first, every block is read back and compared
    sdsrv_volume.py --dev DIR/ch2 put NAME.DSK FILE --changed-from OLD --backup B --yes-write
                                                                only the blocks of FILE that differ from OLD (the image the card holds now): each of them is read from
                                                                the card first and must equal the block of OLD (else nothing is written); B holds (LBA, sector) records
    sdsrv_volume.py --dev DIR/ch2 restore B --yes-write         write the (LBA, sector) records of a backup of alloc or put --changed-from back
    sdsrv_volume.py --dev DIR/ch2 boot NAME.DSK --backup B --yes-write
                                                                write the boot record of NAME.DSK into sector 1; the old sector 1 is saved in B
    sdsrv_volume.py --dev DIR/ch2 boot --restore B --yes-write  write the saved sector 1 back (switch to the earlier boot volume)

It writes only the sectors of the named volume file (inside its extent: FILE must fit), sector 1, and, for alloc, the sectors of the allocation bitmap and of the
root directory that change; nothing else, and nothing without --yes-write.
The CPU of the SoC must be idle (no program on the PDP-11). The card is slow to read (about 33 KB/s over the link): 10 MB take 5 minutes.
"""
import argparse
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import rt11sd_map as rm          # noqa: E402
import sdsrv                     # noqa: E402

SECTOR = 512


class RemoteCard:
    """The Card interface of rt11sd_map.py on the card behind sdsrv.Card: read only except for the sectors that put() and boot() write."""

    def __init__(self, card, progress=False):
        self.c = card
        self.path = 'sdsrv'
        self.sectors = card.capacity() // SECTOR
        self.is_image = False
        self.writable = False
        self.cache = {}
        self.progress = progress

    def read(self, lba, count=1):
        if count > 1 and not any(i in self.cache for i in range(lba, lba + count)):
            for j, blk in enumerate(self.c.read_blocks(lba, count, agree=True)):       # two CMD18 streams, a voted read where they differ
                self.cache[lba + j] = blk
        out = b''
        for i in range(lba, lba + count):
            if i not in self.cache:
                self.cache[i] = self.c.read_block(i)
            out += self.cache[i]
        return out

    def matches(self, lba, expected):
        """One read; only when it differs the voted read decides (the card flips a bit in some reads of some blocks)."""
        return self.c.read_block(lba, agree=False) == expected or self.c.read_block(lba) == expected

    def write_block(self, lba, data):
        assert len(data) == SECTOR
        self.c.write_block(lba, data)
        if not self.matches(lba, data):
            raise rm.MapError('verify failed at sector %d' % lba)
        self.cache[lba] = data

    def write_blocks(self, lba, data):
        """The blocks of `data` from lba, verified by one CMD18 stream (single reads; a block that differs is decided by the voted read)."""
        n = len(data) // SECTOR
        for j in range(n):
            self.c.write_block(lba + j, data[j * SECTOR:(j + 1) * SECTOR])
        got = self.c.read_blocks(lba, n, agree=False)
        for j in range(n):
            want = data[j * SECTOR:(j + 1) * SECTOR]
            if got[j] != want and not self.matches(lba + j, want):
                raise rm.MapError('verify failed at sector %d' % (lba + j))
            self.cache[lba + j] = want

    def close(self):
        pass


def volume(card):
    parts, vol = rm.open_volume(card)
    return vol


def find_file(vol, name):
    f = vol.find(name)
    if f is None:
        raise rm.MapError('%s is not in the root directory of the card' % name)
    if f['length'] == 0:
        raise rm.MapError('%s is empty (size 0): create it with the size of the volume first' % name)
    if not vol.contiguous(f):
        raise rm.MapError('%s is fragmented: SD.SYS cannot map it' % name)
    return vol.cluster_lba(f['first']), f['length'] // SECTOR


def entry_set_checksum(es):
    cs = 0
    for i, b in enumerate(es):
        if i in (2, 3):
            continue
        cs = (((cs << 15) | (cs >> 1)) & 0xFFFF) + b & 0xFFFF
    return cs


def find_entry_set(vol, name):
    """(dir, offset, count, lbas): the root directory as a bytearray `dir` (its clusters in order), the offset of the 0x85 entry of the file `name`,
    the number of entries of the set, and the LBA of every sector of `dir`."""
    d, lbas = bytearray(), []
    for c in vol.chain(vol.root):
        d += vol.card.read(vol.cluster_lba(c), vol.cluster_sectors)
        lbas += [vol.cluster_lba(c) + i for i in range(vol.cluster_sectors)]
    want = rm.ascii_key(name)
    for off in range(0, len(d), 32):
        if d[off] == 0:
            break
        if d[off] == 0x85 and d[off + 1] >= 2:
            n = d[off + 1] + 1
            nm = ''.join(chr(u) for i in range(2, n) if d[off + 32 * i] == 0xC1 for u in struct.unpack_from('<15H', d, off + 32 * i + 2))
            nchars = d[off + 32 + 3] if d[off + 32] == 0xC0 else 0
            if rm.ascii_key(nm[:nchars]) == want:
                return d, off, n, lbas
    raise rm.MapError('%s is not in the root directory of the card' % name)


def bitmap_info(vol):
    for e in vol.root_entries():
        if e[0] == 0x81:
            return struct.unpack_from('<I', e, 20)[0], struct.unpack_from('<Q', e, 24)[0]
    raise rm.MapError('the root directory has no allocation bitmap')


def cmd_alloc(card, a):
    vol = volume(card)
    d, off, n, lbas = find_entry_set(vol, a.name)
    stream = off + 32
    if d[stream] != 0xC0:
        raise rm.MapError('the entry set of %s has no stream extension' % a.name)
    length, first = struct.unpack_from('<Q', d, stream + 24)[0], struct.unpack_from('<I', d, stream + 20)[0]
    if length != 0 or first != 0:
        raise rm.MapError('%s is not empty (size %d, first cluster %d): alloc only gives space to an empty file' % (a.name, length, first))
    if not 1 <= a.blocks <= rm.MAX_BLOCKS:
        raise rm.MapError('BLOCKS is 1 .. %d' % rm.MAX_BLOCKS)
    size = a.blocks * SECTOR
    need = -(-size // vol.cluster_bytes)
    bcl, blen = bitmap_info(vol)
    blba = vol.cluster_lba(bcl)
    bm = bytearray(card.read(blba, -(-blen // SECTOR)))[:blen]
    used = lambda c: bm[(c - 2) // 8] >> ((c - 2) % 8) & 1
    # the first free run of `need` clusters after the highest allocated cluster (the volume files then stay one block at the end)
    top = max(c for c in range(2, vol.clusters + 2) if used(c))
    c0 = top + 1
    if c0 + need > vol.clusters + 2:
        raise rm.MapError('no room: %d clusters needed after cluster %d, the volume has %d' % (need, top, vol.clusters))
    new_bm = bytearray(bm)
    for c in range(c0, c0 + need):
        new_bm[(c - 2) // 8] |= 1 << ((c - 2) % 8)
    nd = bytearray(d)
    nd[stream + 1] = 3                                           # AllocationPossible | NoFatChain
    struct.pack_into('<Q', nd, stream + 8, size)                 # ValidDataLength
    struct.pack_into('<I', nd, stream + 20, c0)
    struct.pack_into('<Q', nd, stream + 24, size)
    struct.pack_into('<H', nd, off + 2, entry_set_checksum(bytes(nd[off:off + 32 * n])))
    bsec = {i: bytes(new_bm[i * SECTOR:(i + 1) * SECTOR].ljust(SECTOR, b'\0')) for i in range(-(-blen // SECTOR))
            if bytes(new_bm[i * SECTOR:(i + 1) * SECTOR].ljust(SECTOR, b'\0')) != bytes(bm[i * SECTOR:(i + 1) * SECTOR].ljust(SECTOR, b'\0'))}
    dsec = {i: bytes(nd[i * SECTOR:(i + 1) * SECTOR]) for i in range(len(d) // SECTOR) if nd[i * SECTOR:(i + 1) * SECTOR] != d[i * SECTOR:(i + 1) * SECTOR]}
    print('%s: %d blocks = %d bytes = %d clusters of %d bytes, the clusters %d .. %d (LBA %08X), after the highest allocated cluster %d'
          % (a.name, a.blocks, size, need, vol.cluster_bytes, c0, c0 + need - 1, vol.cluster_lba(c0), top))
    print('sectors that change: bitmap %s, root directory %s' % ([hex(blba + i) for i in sorted(bsec)], [hex(lbas[i]) for i in sorted(dsec)]))
    if not a.yes_write:
        print('write changes the card: add --backup FILE --yes-write', file=sys.stderr)
        return 2
    if not a.backup:
        raise rm.MapError('--backup FILE is required: the sectors that change are saved there')
    if os.path.exists(a.backup):
        raise rm.MapError('%s exists: the backup would be overwritten' % a.backup)
    with open(a.backup, 'wb') as b:                              # the record: LBA (4 bytes LE) + the sector
        for lba in [blba + i for i in sorted(bsec)] + [lbas[i] for i in sorted(dsec)]:
            b.write(struct.pack('<I', lba) + card.c.read_block(lba))
    for i in sorted(bsec):                                       # the bitmap first: an interrupted run leaves unreferenced clusters
        card.write_block(blba + i, bsec[i])
    for i in sorted(dsec):
        card.write_block(lbas[i], dsec[i])
    print('written; read back: ok')
    return 0


def cmd_scan(card, a):
    vol = volume(card)
    ini = rm.parse_ini(vol.read_file(vol.find('RT11SDIO.INI')).decode('ascii', 'replace')) if vol.find('RT11SDIO.INI') else []
    print('partition 1: exFAT, %d clusters' % vol.clusters)
    for r in rm.map_units(vol, ini):
        print(rm.format_unit(r))
        for w in r['warnings']:
            print('  warning: %s' % w)
    for f in vol.root_files():
        print('  root: %-24s first cluster %-8d %12d bytes  LBA %08X' % (f['name'], f['first'], f['length'], vol.cluster_lba(f['first'])))
    return 0


def cmd_show(card, a):
    rec = rm.parse_record(card.read(1))
    print('no boot record in sector 1' if rec is None else 'boot record: version %d, flags %d, START LBA %08X, %d blocks' % rec)
    return 0


def cmd_put(card, a):
    vol = volume(card)
    start, blocks = find_file(vol, a.name)
    data = open(a.file, 'rb').read()
    data += bytes(-len(data) % SECTOR)
    n = len(data) // SECTOR
    if n > blocks:
        raise rm.MapError('%s has %d blocks, the file %s needs %d' % (a.name, blocks, a.file, n))
    print('%s: LBA %08X, %d blocks; the image has %d blocks' % (a.name, start, blocks, n))
    if a.changed_from:
        return put_changed(card, a, start, data, n)
    if not a.yes_write:
        print('write changes the card: add --backup FILE --yes-write', file=sys.stderr)
        return 2
    if not a.backup:
        raise rm.MapError('--backup FILE is required: the first %d sectors of %s are saved there before they are overwritten' % (n, a.name))
    if os.path.exists(a.backup):
        raise rm.MapError('%s exists: the backup would be overwritten' % a.backup)
    with open(a.backup, 'wb') as b:
        for i in range(0, n, 64):
            m = min(64, n - i)
            for blk in card.c.read_blocks(start + i, m, agree=a.vote_backup):
                b.write(blk)
            print('\rbackup %d / %d blocks' % (i + m, n), end='', file=sys.stderr, flush=True)
    print(file=sys.stderr)
    for i in range(0, n, 64):
        m = min(64, n - i)
        card.write_blocks(start + i, data[i * SECTOR:(i + m) * SECTOR])
        print('\r%d / %d blocks written and verified' % (i + m, n), end='', file=sys.stderr, flush=True)
    print(file=sys.stderr)
    return 0


def put_changed(card, a, start, data, n):
    old = open(a.changed_from, 'rb').read()
    old += bytes(-len(old) % SECTOR)
    if len(old) != len(data):
        raise rm.MapError('%s has %d blocks, %s has %d: they must be the same size' % (a.changed_from, len(old) // SECTOR, a.file, n))
    diff = [i for i in range(n) if data[i * SECTOR:(i + 1) * SECTOR] != old[i * SECTOR:(i + 1) * SECTOR]]
    print('%d of %d blocks differ from %s: %s' % (len(diff), n, a.changed_from, diff[:40]))
    if not a.yes_write:
        print('write changes the card: add --backup FILE --yes-write', file=sys.stderr)
        return 2
    if not a.backup:
        raise rm.MapError('--backup FILE is required: the blocks that change are saved there')
    if os.path.exists(a.backup):
        raise rm.MapError('%s exists: the backup would be overwritten' % a.backup)
    cur = {}
    for i in diff:                                                # the card must hold OLD there: nothing is written otherwise
        cur[i] = old[i * SECTOR:(i + 1) * SECTOR]
        if not card.matches(start + i, cur[i]):
            raise rm.MapError('block %d of %s is not what %s has: the card was changed, nothing written' % (i, a.name, a.changed_from))
    with open(a.backup, 'wb') as b:
        for i in diff:
            b.write(struct.pack('<I', start + i) + cur[i])
    for i in diff:
        card.write_block(start + i, data[i * SECTOR:(i + 1) * SECTOR])
    print('%d blocks written and verified' % len(diff))
    return 0


def cmd_restore(card, a):
    rec = open(a.file, 'rb').read()
    if len(rec) % (4 + SECTOR):
        raise rm.MapError('%s is not a backup of (LBA, sector) records' % a.file)
    items = [(struct.unpack_from('<I', rec, i)[0], rec[i + 4:i + 4 + SECTOR]) for i in range(0, len(rec), 4 + SECTOR)]
    print('%d sectors: %s' % (len(items), ['%#x' % l for l, _ in items[:40]]))
    if not a.yes_write:
        print('write changes the card: add --yes-write', file=sys.stderr)
        return 2
    for lba, sec in items:
        card.write_block(lba, sec)
    print('%d sectors written and verified' % len(items))
    return 0


def cmd_boot(card, a):
    if a.restore:
        data = open(a.restore, 'rb').read()
        if len(data) != SECTOR:
            raise rm.MapError('%s is not a saved sector (512 bytes)' % a.restore)
        what = 'the saved sector 1 of %s' % a.restore
        new = data
    else:
        if not a.name:
            raise rm.MapError('boot needs NAME.DSK or --restore FILE')
        vol = volume(card)
        start, blocks = find_file(vol, a.name)
        new = rm.make_record(start, blocks)
        what = 'the boot record of %s (START LBA %08X, %d blocks)' % (a.name, start, blocks)
    old = card.read(1)
    print('sector 1 now: %s' % ('a boot record' if old[:8] == rm.MAGIC else 'not a boot record (%s)' % old[:8].hex()))
    print('sector 1 will hold: %s' % what)
    if not a.yes_write:
        print('write changes the card: add --yes-write', file=sys.stderr)
        return 2
    if not a.restore:
        if not a.backup:
            raise rm.MapError('--backup FILE is required: the old sector 1 is saved there')
        if os.path.exists(a.backup):
            raise rm.MapError('%s exists: the backup would be overwritten' % a.backup)
        open(a.backup, 'wb').write(old)
    elif old[:8] != rm.MAGIC and any(old):
        raise rm.MapError('sector 1 is neither empty nor a boot record: not overwritten')
    card.write_block(1, new)
    print('written; read back: ok')
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--dev', required=True, help='the PTY of channel 2 of cpu11_mux.py (DIR/ch2)')
    p.add_argument('--divider', type=int, default=3, help='the SD clock divider (3: 25 MHz at the 100 MHz clock of the QA7)')
    p.add_argument('--one-bit', action='store_true')
    p.add_argument('--words', type=int, default=sdsrv.MAX_WORDS, help='words per FIFO frame: 15 (the 64 byte FIFO of the channel), 63 with MUX_FIFO_AW = 9')
    sub = p.add_subparsers(dest='cmd', required=True)
    sub.add_parser('scan')
    sub.add_parser('show')
    q = sub.add_parser('alloc')
    q.add_argument('name')
    q.add_argument('blocks', type=int)
    q.add_argument('--backup')
    q.add_argument('--yes-write', action='store_true')
    q = sub.add_parser('put')
    q.add_argument('name')
    q.add_argument('file')
    q.add_argument('--backup')
    q.add_argument('--changed-from')
    q.add_argument('--vote-backup', action='store_true', help='read every block of the backup three times (default: once, the extent is free space)')
    q.add_argument('--yes-write', action='store_true')
    q = sub.add_parser('restore')
    q.add_argument('file')
    q.add_argument('--yes-write', action='store_true')
    q = sub.add_parser('boot')
    q.add_argument('name', nargs='?')
    q.add_argument('--backup')
    q.add_argument('--restore')
    q.add_argument('--yes-write', action='store_true')
    a = p.parse_args(argv)
    link = sdsrv.Link.open(a.dev)
    ctl = sdsrv.Controller(link)
    ctl.max_words = a.words
    card = RemoteCard(sdsrv.Card(ctl, a.divider, not a.one_bit).init())
    try:
        return {'scan': cmd_scan, 'show': cmd_show, 'alloc': cmd_alloc, 'put': cmd_put, 'restore': cmd_restore, 'boot': cmd_boot}[a.cmd](card, a)
    except (rm.MapError, sdsrv.SdError) as e:
        print('error: %s' % e, file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
