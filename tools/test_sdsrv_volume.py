#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Tests of sdsrv_volume.py on a card image made by tools/simh/make_card.py (needs mkfs.exfat: MKFS_EXFAT): the card behind sdsrv.Card is a file."""
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import rt11sd_map as rm          # noqa: E402
import sdsrv_volume as sv        # noqa: E402

HAVE_MKFS = bool(shutil.which(os.environ.get('MKFS_EXFAT', 'mkfs.exfat')))


class FakeSd:
    """What sdsrv.Card offers (read_block, write_block, capacity) on an image file; counts the writes per sector."""

    def __init__(self, path):
        self.f = open(path, 'r+b')
        self.writes = {}
        self.single = 0                 # reads without voting
        self.voted = 0                  # reads with voting (agree = True)
        self.noise = set()              # LBAs whose single reads have a flipped bit (the voted read is right)

    def capacity(self):
        self.f.seek(0, 2)
        return self.f.tell()

    def read_block(self, lba, tries=3, agree=True):
        self.f.seek(lba * 512)
        d = self.f.read(512)
        if agree:
            self.voted += 1
            return d
        self.single += 1
        if lba in self.noise:
            d = bytes([d[0] ^ 0x10]) + d[1:]
        return d

    def read_blocks(self, lba, count, agree=False, chunk=64):
        if agree:
            self.voted += count
            self.f.seek(lba * 512)
            d = self.f.read(count * 512)
            return [d[i * 512:(i + 1) * 512] for i in range(count)]
        return [self.read_block(lba + i, agree=False) for i in range(count)]

    def write_block(self, lba, data):
        self.writes[lba] = self.writes.get(lba, 0) + 1
        self.f.seek(lba * 512)
        self.f.write(data)
        self.f.flush()


class Args:
    def __init__(self, **kw):
        self.name = self.file = self.backup = self.restore = self.changed_from = None
        self.vote_backup = False
        self.yes_write = False
        self.__dict__.update(kw)


@unittest.skipUnless(HAVE_MKFS, 'mkfs.exfat is not installed')
class T(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.img = os.path.join(self.d, 'card.img')
        subprocess.run([sys.executable, os.path.join(HERE, 'simh', 'make_card.py'), self.img, '--mb', '64', '--volume', 'SYS.DSK:2048',
                        '--volume', 'DISK1.DSK:2048', '--volume', 'EMPTY.DSK:0', '--ini', 'SD0=SYS.DSK\nSD1=DISK1.DSK'],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.orig = open(self.img, 'rb').read()
        self.sd = FakeSd(self.img)
        self.card = sv.RemoteCard(self.sd)

    def tearDown(self):
        shutil.rmtree(self.d)

    def lba(self, name):
        return sv.find_file(sv.volume(self.card), name)[0]

    def test_scan_and_show(self):
        self.assertEqual(sv.cmd_scan(self.card, Args()), 0)
        self.assertEqual(sv.cmd_show(self.card, Args()), 0)

    def test_put_writes_only_the_extent_and_saves_it(self):
        vol = os.path.join(self.d, 'xm.dsk')
        data = bytes((i * 7 + 3) & 255 for i in range(1000 * 512))
        open(vol, 'wb').write(data)
        bak = os.path.join(self.d, 'b.bak')
        self.assertEqual(sv.cmd_put(self.card, Args(name='DISK1.DSK', file=vol)), 2)           # no --yes-write: nothing happens
        self.assertEqual(open(self.img, 'rb').read(), self.orig)
        self.assertEqual(sv.cmd_put(self.card, Args(name='DISK1.DSK', file=vol, backup=bak, yes_write=True)), 0)
        start = self.lba('DISK1.DSK')
        img = open(self.img, 'rb').read()
        self.assertEqual(img[start * 512:start * 512 + len(data)], data)
        self.assertEqual(open(bak, 'rb').read(), self.orig[start * 512:start * 512 + len(data)])      # the saved extent
        changed = [i for i in range(len(img) // 512) if img[i * 512:(i + 1) * 512] != self.orig[i * 512:(i + 1) * 512]]
        self.assertTrue(all(start <= i < start + 1000 for i in changed))                       # nothing outside the extent
        self.assertEqual(sorted(self.sd.writes), list(range(start, start + 1000)))
        with self.assertRaises(rm.MapError):                                                    # an existing backup is not overwritten
            sv.cmd_put(self.card, Args(name='DISK1.DSK', file=vol, backup=bak, yes_write=True))

    def test_put_changed_blocks_only_and_restore(self):
        start = self.lba('DISK1.DSK')
        old = bytes((i * 5 + 1) & 255 for i in range(100 * 512))
        oldf = os.path.join(self.d, 'old.dsk')
        open(oldf, 'wb').write(old)
        sv.cmd_put(self.card, Args(name='DISK1.DSK', file=oldf, backup=os.path.join(self.d, 'full.bak'), yes_write=True))     # the card holds OLD
        new = bytearray(old)
        new[3 * 512 + 7] ^= 0xFF
        new[50 * 512:51 * 512] = bytes(512)
        newf = os.path.join(self.d, 'new.dsk')
        open(newf, 'wb').write(new)
        self.sd.writes.clear()
        bak = os.path.join(self.d, 'c.bak')
        self.assertEqual(sv.cmd_put(self.card, Args(name='DISK1.DSK', file=newf, changed_from=oldf)), 2)
        self.assertEqual(sv.cmd_put(self.card, Args(name='DISK1.DSK', file=newf, changed_from=oldf, backup=bak, yes_write=True)), 0)
        self.assertEqual(sorted(self.sd.writes), [start + 3, start + 50])                        # only the two blocks that differ
        self.assertEqual(open(self.img, 'rb').read()[start * 512:start * 512 + len(new)], bytes(new))
        self.sd.writes.clear()
        other = bytearray(new)                                                                   # an OLD that is not what the card holds
        other[50 * 512 + 1] = 0x55
        otherf = os.path.join(self.d, 'other.dsk')
        open(otherf, 'wb').write(other)
        nn = bytearray(new)
        nn[50 * 512 + 2] = 0x66
        nnf = os.path.join(self.d, 'nn.dsk')
        open(nnf, 'wb').write(nn)
        with self.assertRaises(rm.MapError):
            sv.cmd_put(self.card, Args(name='DISK1.DSK', file=nnf, changed_from=otherf, backup=os.path.join(self.d, 'd.bak'), yes_write=True))
        self.assertEqual(self.sd.writes, {})
        self.assertEqual(sv.cmd_restore(self.card, Args(file=bak, yes_write=True)), 0)
        self.assertEqual(open(self.img, 'rb').read()[start * 512:start * 512 + len(old)], old)   # back to OLD

    def test_put_reads_once_and_votes_only_on_a_mismatch(self):
        start = self.lba('DISK1.DSK')
        data = bytes((i * 3 + 1) & 255 for i in range(40 * 512))
        f = os.path.join(self.d, 'v.dsk')
        open(f, 'wb').write(data)
        self.sd.single = self.sd.voted = 0
        sv.cmd_put(self.card, Args(name='DISK1.DSK', file=f, backup=os.path.join(self.d, 'v1.bak'), yes_write=True))
        self.assertEqual((self.sd.single, self.sd.voted), (80, 0))            # 40 blocks: one backup read and one verify read each, no vote
        self.sd.single = self.sd.voted = 0
        sv.cmd_put(self.card, Args(name='DISK1.DSK', file=f, backup=os.path.join(self.d, 'v2.bak'), yes_write=True, vote_backup=True))
        self.assertEqual((self.sd.single, self.sd.voted), (40, 40))           # --vote-backup: the backup is voted
        # a noisy single read of the verify: the voted read decides, the write is accepted
        self.sd.noise = {start + 7}
        self.sd.single = self.sd.voted = 0
        sv.cmd_put(self.card, Args(name='DISK1.DSK', file=f, backup=os.path.join(self.d, 'v3.bak'), yes_write=True))
        self.assertEqual(self.sd.voted, 1)
        # the data really on the card differs: the vote does not hide it
        class Bad(FakeSd):
            def write_block(s, lba, d):
                super().write_block(lba, d[:10] + b'\xAA' + d[11:])
        bad = sv.RemoteCard(Bad(self.img))
        with self.assertRaises(rm.MapError):
            sv.cmd_put(bad, Args(name='DISK1.DSK', file=f, backup=os.path.join(self.d, 'v4.bak'), yes_write=True))

    def test_put_refuses(self):
        big = os.path.join(self.d, 'big.dsk')
        open(big, 'wb').write(bytes(2049 * 512))
        with self.assertRaises(rm.MapError):
            sv.cmd_put(self.card, Args(name='DISK1.DSK', file=big, backup=os.path.join(self.d, 'x'), yes_write=True))      # larger than the file
        with self.assertRaises(rm.MapError):
            sv.cmd_put(self.card, Args(name='EMPTY.DSK', file=big, backup=os.path.join(self.d, 'x'), yes_write=True))      # an empty file
        with self.assertRaises(rm.MapError):
            sv.cmd_put(self.card, Args(name='NOPE.DSK', file=big, backup=os.path.join(self.d, 'x'), yes_write=True))
        small = os.path.join(self.d, 's.dsk')
        open(small, 'wb').write(bytes(512))
        with self.assertRaises(rm.MapError):                                                    # no backup name
            sv.cmd_put(self.card, Args(name='DISK1.DSK', file=small, yes_write=True))
        self.assertEqual(open(self.img, 'rb').read(), self.orig)
        self.assertEqual(self.sd.writes, {})

    def test_alloc_gives_an_empty_file_its_extent(self):
        bak = os.path.join(self.d, 'a.bak')
        self.assertEqual(sv.cmd_alloc(self.card, Args(name='EMPTY.DSK', blocks=2049)), 2)         # no --yes-write: nothing happens
        self.assertEqual(open(self.img, 'rb').read(), self.orig)
        self.assertEqual(sv.cmd_alloc(self.card, Args(name='EMPTY.DSK', blocks=2049, backup=bak, yes_write=True)), 0)
        card2 = sv.RemoteCard(FakeSd(self.img))                                                   # a new reader: nothing cached
        start, blocks = sv.find_file(sv.volume(card2), 'EMPTY.DSK')
        self.assertEqual(blocks, 2049)
        for n in ('SYS.DSK', 'DISK1.DSK', 'RT11SDIO.INI'):                                         # the others are where they were
            self.assertEqual(sv.find_file(sv.volume(card2), n)[0] if n != 'RT11SDIO.INI' else 1, sv.find_file(sv.volume(self.card), n)[0] if n != 'RT11SDIO.INI' else 1)
        img = open(self.img, 'rb').read()
        changed = [i for i in range(len(img) // 512) if img[i * 512:(i + 1) * 512] != self.orig[i * 512:(i + 1) * 512]]
        self.assertTrue(1 <= len(changed) <= 3, changed)                                           # the bitmap and the directory sector(s)
        self.assertEqual(sorted(self.sd.writes), changed)
        with self.assertRaises(rm.MapError):                                                       # not empty any more
            sv.cmd_alloc(card2, Args(name='EMPTY.DSK', blocks=10, backup=os.path.join(self.d, 'b2'), yes_write=True))
        fsck = shutil.which('fsck.exfat')
        if fsck:                                                                                   # the volume is consistent
            part = os.path.join(self.d, 'part.img')
            with open(self.img, 'rb') as s, open(part, 'wb') as o:
                s.seek(2048 * 512)
                o.write(s.read())
            r = subprocess.run([fsck, '-n', part], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        # the backup holds the old sectors: writing them back restores the card
        with open(bak, 'rb') as b:
            rec = b.read()
        for i in range(0, len(rec), 4 + 512):
            lba = struct.unpack_from('<I', rec, i)[0]
            self.sd.write_block(lba, rec[i + 4:i + 4 + 512])
        self.assertEqual(open(self.img, 'rb').read(), self.orig)

    def test_boot_record_and_restore(self):
        bak = os.path.join(self.d, 's1.bak')
        self.assertEqual(sv.cmd_boot(self.card, Args(name='DISK1.DSK', backup=bak)), 2)
        self.assertEqual(self.sd.writes, {})
        self.assertEqual(sv.cmd_boot(self.card, Args(name='DISK1.DSK', backup=bak, yes_write=True)), 0)
        start = self.lba('DISK1.DSK')
        rec = rm.parse_record(open(self.img, 'rb').read()[512:1024])
        self.assertEqual((rec[2], rec[3]), (start, 2048))
        self.assertEqual(sorted(self.sd.writes), [1])                                           # sector 1 only
        # the same record as the host tool writes
        ref = os.path.join(self.d, 'ref.img')
        shutil.copy(os.path.join(self.d, 'card.img'), ref)
        self.assertEqual(sv.cmd_boot(self.card, Args(restore=bak, yes_write=True)), 0)
        self.assertEqual(open(self.img, 'rb').read(), self.orig)                                # back to the old sector 1
        subprocess.run([sys.executable, os.path.join(HERE, 'rt11sd_map.py'), 'write', self.img, '--volume', 'DISK1.DSK', '--yes'], check=True,
                       stdout=subprocess.DEVNULL)
        self.assertEqual(open(self.img, 'rb').read()[512:1024], open(ref, 'rb').read()[512:1024])


if __name__ == '__main__':
    unittest.main()
