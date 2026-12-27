#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Tests of rt11sd_map.py on exFAT images. The partitions are made by mkfs.exfat (exfatprogs: MKFS_EXFAT or the PATH), the files are put into them by the
builder below (what a host does: entry sets, bitmap, FAT or NoFatChain), and fsck.exfat (FSCK_EXFAT or the PATH) checks that the builder made valid images.
No root, no mount. Run: python3 -m unittest tools/test_rt11sd_map.py   (the tests are skipped without mkfs.exfat)."""
import contextlib
import io
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rt11sd_map as m

MKFS = os.environ.get('MKFS_EXFAT') or shutil.which('mkfs.exfat')
FSCK = os.environ.get('FSCK_EXFAT') or shutil.which('fsck.exfat')
SEC = 512


def checksum(entries):
    cs = 0
    for i, b in enumerate(entries):
        if i in (2, 3):
            continue
        cs = (((cs << 15) | (cs >> 1)) + b) & 0xFFFF
    return cs


def name_hash(name):
    h = 0
    for b in name.upper().encode('utf-16-le'):
        h = (((h << 15) | (h >> 1)) + b) & 0xFFFF
    return h


class Part:
    """An exFAT partition image (a file) and a builder for it."""

    def __init__(self, path, mb, cluster_bytes):
        with open(path, 'wb') as f:
            f.truncate(mb << 20)
        subprocess.run([MKFS, '-c', str(cluster_bytes), '-L', 'TEST', path], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.path = path
        self.f = open(path, 'r+b')
        b = self.rd(0, SEC)
        (self.fat_off, self.fat_len, self.heap_off, self.clusters, self.root) = struct.unpack_from('<IIIII', b, 80)
        self.spc = 1 << b[109]
        self.cb = self.spc * SEC
        # the allocation bitmap entry of the root directory
        for e in self.dir_entries():
            if e[0] == 0x81:
                self.bm_first, self.bm_len = struct.unpack_from('<I', e, 20)[0], struct.unpack_from('<Q', e, 24)[0]

    def rd(self, off, n):
        self.f.seek(off)
        return self.f.read(n)

    def wr(self, off, data):
        self.f.seek(off)
        self.f.write(data)

    def coff(self, c):
        return (self.heap_off + (c - 2) * self.spc) * SEC

    def fat_get(self, c):
        return struct.unpack('<I', self.rd(self.fat_off * SEC + 4 * c, 4))[0]

    def fat_set(self, c, v):
        self.wr(self.fat_off * SEC + 4 * c, struct.pack('<I', v))

    def root_chain(self):
        out, c = [], self.root
        while True:
            out.append(c)
            c = self.fat_get(c)
            if c >= m.EOC:
                return out

    def dir_entries(self):
        for c in self.root_chain():
            d = self.rd(self.coff(c), self.cb)
            for i in range(0, self.cb, 32):
                yield d[i:i + 32]

    def bit(self, c):
        return (self.rd(self.coff(self.bm_first) + (c - 2) // 8, 1)[0] >> ((c - 2) % 8)) & 1

    def mark(self, c, used=True):
        off = self.coff(self.bm_first) + (c - 2) // 8
        v = self.rd(off, 1)[0]
        v = v | (1 << ((c - 2) % 8)) if used else v & ~(1 << ((c - 2) % 8))
        self.wr(off, bytes([v]))

    def alloc(self, n, scattered=False):
        if scattered:
            out, c = [], 2
            while len(out) < n and c < self.clusters + 2:
                if not self.bit(c):
                    out.append(c)
                    c += 2          # leave a gap
                else:
                    c += 1
            assert len(out) == n
            return out
        run = []
        for c in range(2, self.clusters + 2):
            if self.bit(c):
                run = []
            else:
                run.append(c)
                if len(run) == n:
                    return run
        raise RuntimeError('image full')

    def add_entries(self, entries):
        """Append the entry set at the first free entry of the root directory; the set may run over into the next cluster
        (a new cluster is chained in when the directory is full)."""
        chain = self.root_chain()
        pos = None
        for k, c in enumerate(chain):
            d = self.rd(self.coff(c), self.cb)
            for i in range(0, self.cb, 32):
                if d[i] == 0:
                    pos = k * self.cb + i
                    break
            if pos is not None:
                break
        if pos is None:
            pos = len(chain) * self.cb          # full to the last entry: the set starts in a new cluster
        while pos + len(entries) > len(chain) * self.cb:
            new = self.alloc(1)[0]
            self.mark(new)
            self.fat_set(chain[-1], new)
            self.fat_set(new, 0xFFFFFFFF)
            self.wr(self.coff(new), bytes(self.cb))
            chain.append(new)
        for off in range(0, len(entries), 32):
            k, i = divmod(pos + off, self.cb)
            self.wr(self.coff(chain[k]) + i, entries[off:off + 32])

    def add_file(self, name, length, mode='nofat', valid=None, data=None, home=True, attr=0x20):
        """mode: 'nofat' (consecutive, NoFatChain), 'fat' (consecutive, a FAT chain), 'frag' (scattered, a FAT chain)."""
        n = -(-length // self.cb)
        cl = self.alloc(n, scattered=(mode == 'frag')) if n else []
        for c in cl:
            self.mark(c)
        if mode != 'nofat' and cl:
            for a, b in zip(cl, cl[1:]):
                self.fat_set(a, b)
            self.fat_set(cl[-1], 0xFFFFFFFF)
        payload = data if data is not None else bytes((i * 7 + 1) & 0xFF for i in range(min(length, 4 * self.cb)))
        if home and length >= 1024 and data is None:
            payload = bytearray(payload)
            payload[512 + 0o760:512 + 0o760 + 8] = b'DECRT11A'
            payload = bytes(payload)
        for i, c in enumerate(cl[:-(-len(payload) // self.cb)]):
            self.wr(self.coff(c), payload[i * self.cb:(i + 1) * self.cb])
        flags = (0x01 | (0x02 if mode == 'nofat' else 0)) if cl else 0
        chars = struct.pack('<%dH' % len(name), *[ord(ch) for ch in name]) if name else b''
        names = []
        for i in range(0, len(name), 15):
            part = name[i:i + 15]
            e = bytearray(32)
            e[0] = 0xC1
            struct.pack_into('<%dH' % len(part), e, 2, *[ord(ch) for ch in part])
            names.append(bytes(e))
        s = bytearray(32)
        s[0], s[1], s[3] = 0xC0, flags, len(name)
        struct.pack_into('<H', s, 4, name_hash(name))
        struct.pack_into('<Q', s, 8, length if valid is None else valid)
        struct.pack_into('<I', s, 20, cl[0] if cl else 0)
        struct.pack_into('<Q', s, 24, length)
        f = bytearray(32)
        f[0], f[1] = 0x85, 1 + len(names)
        struct.pack_into('<H', f, 4, attr)
        entries = bytes(f) + bytes(s) + b''.join(names)
        cs = checksum(entries)
        entries = entries[:2] + struct.pack('<H', cs) + entries[4:]
        self.add_entries(entries)
        return cl

    def close(self):
        self.f.close()


def make_card(path, part_path, start):
    """A card image: the MBR, a gap, the partition image at the sector `start` (type 07)."""
    size = os.path.getsize(part_path) // SEC
    mbr = bytearray(SEC)
    mbr[446 + 4] = 0x07
    struct.pack_into('<II', mbr, 446 + 8, start, size)
    mbr[510:512] = b'\x55\xaa'
    with open(path, 'wb') as f:
        f.write(mbr)
        f.truncate(start * SEC)
        f.seek(start * SEC)
        with open(part_path, 'rb') as p:
            shutil.copyfileobj(p, f)


def slurp(path):
    with open(path, 'rb') as f:
        return f.read()


def run_cli(*args):
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = m.main(list(args))
    return rc, out.getvalue(), err.getvalue()


@unittest.skipUnless(MKFS, 'mkfs.exfat (exfatprogs) not found: set MKFS_EXFAT')
class ExFatCases(unittest.TestCase):
    START = 2048

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix='rt11sd_')
        self.addCleanup(shutil.rmtree, self.d, True)

    def image(self, mb=8, cluster=4096, files=(), ini=None, start=None):
        """files: (name, length, mode, valid) tuples. Returns the card path."""
        pp = os.path.join(self.d, 'part.img')
        p = Part(pp, mb, cluster)
        self.p = p
        self.files = {}
        for f in files:
            name, length = f[0], f[1]
            mode = f[2] if len(f) > 2 else 'nofat'
            valid = f[3] if len(f) > 3 else None
            self.files[name] = p.add_file(name, length, mode, valid)
        if ini is not None:
            data = ini.encode('ascii')
            self.files['RT11SDIO.INI'] = p.add_file('RT11SDIO.INI', len(data), 'nofat', data=data)
        p.close()
        if FSCK:
            r = subprocess.run([FSCK, pp], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            self.assertEqual(r.returncode, 0, 'fsck.exfat rejects the image the builder made:\n' + r.stdout.decode())
        card = os.path.join(self.d, 'card.img')
        make_card(card, pp, start or self.START)
        return card

    def vol(self, card):
        c = m.Card(card)
        self.addCleanup(c.close)
        return m.open_volume(c)[1]

    def test_mkfs_geometry(self):
        card = self.image()
        v = self.vol(card)
        self.assertEqual(v.cluster_bytes, 4096)
        self.assertEqual(v.base, self.START)
        self.assertEqual(len(v.root_files()), 0)

    def test_contiguous_nofatchain_maps_to_the_data(self):
        card = self.image(files=[('A.DSK', 256 * 1024, 'nofat')], ini='SD0=A.DSK\n')
        v = self.vol(card)
        r = m.map_units(v, m.parse_ini('SD0=a.dsk'))[0]
        self.assertIsNone(r['problem'], r)
        self.assertEqual(r['blocks'], 512)
        first = self.files['A.DSK'][0]
        self.assertEqual(r['start'], self.START + v.heap_off + (first - 2) * 8)
        # the sector that the mapping names holds the first bytes of the file
        self.assertEqual(v.card.read(r['start'])[:16], bytes((i * 7 + 1) & 0xFF for i in range(16)))
        self.assertEqual(r['warnings'], [])

    def test_contiguous_with_a_fat_chain(self):
        card = self.image(files=[('B.DSK', 64 * 1024, 'fat')])
        r = m.map_units(self.vol(card), m.parse_ini('SD1=B.DSK'))[0]
        self.assertIsNone(r['problem'])
        self.assertEqual(r['blocks'], 128)

    def test_fragmented_is_not_mapped(self):
        card = self.image(files=[('C.DSK', 64 * 1024, 'frag')])
        r = m.map_units(self.vol(card), m.parse_ini('SD0=C.DSK'))[0]
        self.assertEqual(r['problem'], 'file is fragmented, not mapped')
        self.assertIsNone(r['start'])

    def test_a_hole_in_a_fat_chain_is_not_contiguous(self):
        card = self.image(files=[('D.DSK', 64 * 1024, 'fat')])
        v = self.vol(card)
        first = self.files['D.DSK'][0]
        self.assertIsNone(m.map_units(v, m.parse_ini('SD0=D.DSK'))[0]['problem'])
        with open(card, 'r+b') as f:                  # cluster first+3 -> first+5: the chain is no longer consecutive
            f.seek((self.START + v.fat_off) * SEC + 4 * (first + 3))
            f.write(struct.pack('<I', first + 5))
        r = m.map_units(self.vol(card), m.parse_ini('SD0=D.DSK'))[0]
        self.assertIn(r['problem'], ('file is fragmented, not mapped',))

    def test_nofatchain_range_outside_the_volume(self):
        card = self.image(files=[('R.DSK', 64 * 1024, 'nofat')])
        v = self.vol(card)
        first = self.files['R.DSK'][0]
        with open(card, 'r+b') as f:                  # the stream entry: DataLength = far more than the volume
            ent = v.card.read(v.cluster_lba(v.root), v.cluster_sectors)
            for i in range(0, len(ent), 32):
                if ent[i] == 0xC0 and struct.unpack_from('<I', ent, i + 20)[0] == first:
                    f.seek(v.cluster_lba(v.root) * SEC + i + 24)
                    f.write(struct.pack('<Q', 1 << 30))
        r = m.map_units(self.vol(card), m.parse_ini('SD0=R.DSK'))[0]
        self.assertIn('leave the volume', r['problem'])

    def test_valid_length_warning(self):
        card = self.image(files=[('E.DSK', 64 * 1024, 'nofat', 0)])
        r = m.map_units(self.vol(card), m.parse_ini('SD0=E.DSK'))[0]
        self.assertIsNone(r['problem'])
        self.assertTrue(any('ValidDataLength' in w for w in r['warnings']))

    def test_a_32_mib_file_is_clamped_to_65535_blocks(self):
        card = self.image(mb=40, cluster=32768, files=[('F.DSK', 32 << 20)])
        r = m.map_units(self.vol(card), m.parse_ini('SD0=F.DSK'))[0]
        self.assertEqual(r['blocks'], 65535)
        self.assertTrue(any('only the first 65535' in w for w in r['warnings']))

    def test_partial_block_empty_missing_and_not_initialised(self):
        card = self.image(files=[('G.DSK', 10000), ('H.DSK', 0), ('I.DSK', 300)])
        v = self.vol(card)
        rs = {r['name']: r for r in m.map_units(v, m.parse_ini('SD0=G.DSK\nSD1=H.DSK\nSD2=NOPE.DSK\nSD3=I.DSK'))}
        self.assertEqual(rs['G.DSK']['blocks'], 19)
        self.assertTrue(any('not a multiple of 512' in w for w in rs['G.DSK']['warnings']))
        self.assertEqual(rs['H.DSK']['problem'], 'file is empty')
        self.assertEqual(rs['NOPE.DSK']['problem'], 'file not found')
        self.assertEqual(rs['I.DSK']['problem'], 'file is smaller than one block')

    def test_home_block_warning(self):
        pp = os.path.join(self.d, 'part.img')
        p = Part(pp, 8, 4096)
        p.add_file('J.DSK', 64 * 1024, home=False)
        p.close()
        card = os.path.join(self.d, 'card.img')
        make_card(card, pp, self.START)
        r = m.map_units(self.vol(card), m.parse_ini('SD0=J.DSK'))[0]
        self.assertIsNone(r['problem'])
        self.assertTrue(any('DECRT11A' in w for w in r['warnings']))

    def test_long_names_deleted_entries_and_case(self):
        name = 'A_NAME_OF_THIRTY_CHARS_EXACT.DSK'[:30]
        card = self.image(files=[(name, 8192), ('Y.DSK', 8192)])
        # delete the second entry set: the type bit 7 of each entry is cleared
        with open(card, 'r+b') as f:
            v = self.vol(card)
            c = v.root
            d = v.card.read(v.cluster_lba(c), v.cluster_sectors)
            idx = [i for i in range(0, len(d), 32) if d[i] == 0x85]
            base = v.cluster_lba(c) * SEC + idx[1]
            for k in range(3):
                f.seek(base + 32 * k)
                f.write(bytes([d[idx[1] + 32 * k] & 0x7F]))
        v = self.vol(card)
        rs = m.map_units(v, m.parse_ini('SD0=%s\nSD1=Y.DSK' % name.lower()))
        self.assertIsNone(rs[0]['problem'])
        self.assertEqual(rs[1]['problem'], 'file not found')

    def test_name_with_three_name_entries(self):
        card = self.image(files=[('A' * 40 + '.DSK', 8192)])
        v = self.vol(card)
        self.assertEqual([f['name'] for f in v.root_files()], ['A' * 40 + '.DSK'])

    def test_root_directory_spanning_several_clusters(self):
        files = [('F%03d.DSK' % i, 4096) for i in range(120)]
        card = self.image(mb=16, files=files, ini='SD0=F119.DSK\nSD1=F000.DSK,RO\n')
        v = self.vol(card)
        self.assertGreater(len(v.chain(v.root)), 1)
        self.assertEqual(len(v.root_files()), 121)
        rc, out, err = run_cli('scan', card)
        self.assertEqual(rc, 0, out + err)
        self.assertIn('SD0: F119.DSK', out)
        self.assertIn('RO', out.split('\n')[1])

    def test_ini_on_the_card_via_the_cli(self):
        card = self.image(files=[('RT11A.DSK', 512 * 1024)], ini='; units\nSD0=RT11A.DSK\nSD3=MISSING.DSK\n')
        rc, out, err = run_cli('scan', card)
        self.assertEqual(rc, 1)
        self.assertIn('SD0: RT11A.DSK', out)
        self.assertIn('1024 blocks', out)
        self.assertIn('SD3: MISSING.DSK', out)
        self.assertIn('file not found', out)

    def test_make_ini(self):
        card = self.image(files=[('A.DSK', 8192), ('B.TXT', 8192), ('C.DSK', 8192, 'frag')])
        rc, out, err = run_cli('make-ini', card)
        self.assertEqual(rc, 0)
        self.assertEqual(out.split('\n')[0], 'SD0=A.DSK')
        self.assertIn('FRAGMENTED', out.split('\n')[1])

    def test_missing_ini_and_non_exfat(self):
        card = self.image(files=[('A.DSK', 8192)])
        rc, out, err = run_cli('scan', card)
        self.assertEqual(rc, 2)
        self.assertIn('RT11SDIO.INI not found', err)
        with open(card, 'r+b') as f:                     # type 0C on an exFAT volume (as formatted by some tools): used, with a warning
            f.seek(446 + 4)
            f.write(b'\x0c')
        rc, out, err = run_cli('scan', card, '--ini', os.path.join(self.d, 'x.ini')) if self.ini_file('SD0=A.DSK') else (None, '', '')
        self.assertEqual(rc, 0, out + err)
        self.assertIn('type 0C', out)
        self.assertIn('SD0: A.DSK', out)
        with open(card, 'r+b') as f:                     # a partition that is not exFAT at all: refused
            f.seek(self.START * SEC + 3)
            f.write(b'NTFS    ')
        rc, out, err = run_cli('scan', card)
        self.assertEqual(rc, 2)
        self.assertIn('not exFAT', err)

    def ini_file(self, text):
        with open(os.path.join(self.d, 'x.ini'), 'w') as f:
            f.write(text)
        return True

    def test_gpt_is_refused_with_a_clear_message(self):
        card = self.image(files=[('A.DSK', 8192)], ini='SD0=A.DSK')
        before = slurp(card)
        with open(card, 'r+b') as f:                     # a GPT header in sector 1 (an MBR that is not protective)
            f.seek(SEC)
            f.write(b'EFI PART' + bytes(8))
        for cmd in (('scan', card), ('make-ini', card), ('write', card, '--volume', 'A.DSK', '--dry-run')):
            rc, out, err = run_cli(*cmd)
            self.assertEqual(rc, 2, cmd)
            self.assertIn('GPT', err)
        with open(card, 'r+b') as f:                     # the protective MBR entry, type EE
            f.seek(SEC)
            f.write(bytes(16))
            f.seek(446 + 4)
            f.write(b'\xee')
        rc, out, err = run_cli('scan', card)
        self.assertEqual(rc, 2)
        self.assertIn('GPT', err)
        self.assertIn('MBR', err)

    def test_no_mbr_and_partition_at_sector_1(self):
        card = self.image(files=[('A.DSK', 8192)], ini='SD0=A.DSK')
        with open(card, 'r+b') as f:
            f.seek(446 + 8)
            f.write(struct.pack('<I', 1))
        self.assertIn('sector 1 would belong', run_cli('scan', card)[2])
        with open(card, 'r+b') as f:
            f.seek(510)
            f.write(b'\0\0')
        self.assertIn('no MBR signature', run_cli('scan', card)[2])

    def test_boot_record_write_show_clear(self):
        card = self.image(files=[('RT11A.DSK', 512 * 1024)], ini='SD0=RT11A.DSK')
        before = slurp(card)
        rc, out, err = run_cli('write', card, '--volume', 'rt11a.dsk', '--dry-run')
        self.assertEqual(rc, 0, err)
        self.assertEqual(slurp(card), before)           # a dry run changes nothing
        rc, out, err = run_cli('write', card, '--volume', 'RT11A.DSK')
        self.assertEqual(rc, 0, err)
        self.assertIn('read back: ok', out)
        after = slurp(card)
        self.assertEqual(after[:SEC], before[:SEC])                 # sector 0 untouched
        self.assertEqual(after[2 * SEC:], before[2 * SEC:])         # everything after sector 1 untouched
        rec = m.parse_record(after[SEC:2 * SEC])
        v = self.vol(card)
        r = m.map_units(v, m.parse_ini('SD0=RT11A.DSK'))[0]
        self.assertEqual(rec, (1, 0, r['start'], 1024))
        rc, out, err = run_cli('show', card)
        self.assertIn('START LBA %d' % r['start'], out)
        # a second write replaces the record, a foreign sector 1 is refused
        self.assertEqual(run_cli('write', card, '--volume', 'RT11A.DSK', '--read-only')[0], 0)
        self.assertEqual(m.parse_record(slurp(card)[SEC:2 * SEC])[1], 1)
        rc, out, err = run_cli('clear', card)
        self.assertEqual(rc, 0)
        self.assertEqual(slurp(card), before)
        with open(card, 'r+b') as f:
            f.seek(SEC)
            f.write(b'SOMEONE ELSES DATA')
        rc, out, err = run_cli('write', card, '--volume', 'RT11A.DSK')
        self.assertEqual(rc, 2)
        self.assertIn('sector 1 is not empty', err)
        self.assertEqual(slurp(card)[SEC:SEC + 18], b'SOMEONE ELSES DATA')
        self.assertEqual(run_cli('clear', card)[0], 0)              # no record: nothing is cleared
        self.assertEqual(slurp(card)[SEC:SEC + 18], b'SOMEONE ELSES DATA')
        self.assertEqual(run_cli('write', card, '--volume', 'RT11A.DSK', '--force')[0], 0)

    def test_boot_record_refuses_a_fragmented_volume(self):
        card = self.image(files=[('X.DSK', 64 * 1024, 'frag')])
        before = slurp(card)
        rc, out, err = run_cli('write', card, '--volume', 'X.DSK')
        self.assertEqual(rc, 2)
        self.assertIn('fragmented', err)
        self.assertEqual(slurp(card), before)


class Pure(unittest.TestCase):
    def test_record_format(self):
        r = m.make_record(0x12345678, 1000)
        self.assertEqual(len(r), 512)
        self.assertEqual(r[:8], b'RT11SDBT')
        self.assertEqual(struct.unpack_from('<HHIHH', r, 8), (1, 0, 0x12345678, 1000, 0))
        self.assertEqual(sum(struct.unpack_from('<11H', r, 0)) & 0xFFFF, 0)
        self.assertEqual(m.parse_record(r), (1, 0, 0x12345678, 1000))
        self.assertIsNone(m.parse_record(bytes(512)))
        bad = bytearray(r)
        bad[12] ^= 1
        with self.assertRaises(m.MapError):
            m.parse_record(bytes(bad))
        bad = bytearray(r)
        bad[300] = 1
        with self.assertRaises(m.MapError):
            m.parse_record(bytes(bad))
        for n in (0, 65536):
            with self.assertRaises(m.MapError):
                m.make_record(1, n)

    def test_ini(self):
        u = m.parse_ini('; c\n\nSD0=A.DSK\r\nsd7 = b.dsk , ro ; tail\n')
        self.assertEqual(u, [(0, 'A.DSK', False), (7, 'b.dsk', True)])
        for text, line in (('SD1=\xe9.DSK', 1), ('SD8=A', 1), ('\nSD0=A\nSD0=B', 3), ('SD0', 1), ('SD0=A,RW', 1), ('SD1=' + 'X' * 31, 1)):
            with self.assertRaises(m.MapError) as c:
                m.parse_ini(text)
            self.assertIn('line %d' % line, str(c.exception))

    def test_ascii_key(self):
        self.assertEqual(m.ascii_key('abc.Dsk'), 'ABC.DSK')
        self.assertNotEqual(m.ascii_key('\u00e9.DSK'), m.ascii_key('E.DSK'))


if __name__ == '__main__':
    unittest.main()
