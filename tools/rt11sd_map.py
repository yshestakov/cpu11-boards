#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""rt11sd_map.py - the host side of the RT-11 SD handler (docs/rt11_sd.md): reads the exFAT first partition of a card (or an image of it),
finds the volume files named in RT11SDIO.INI, checks that each one is contiguous and prints the mapping SDn -> start sector, size.
It is the reference of SD_SCAN.SAV (the same algorithm), and it writes the boot record of section 8 into sector 1.

  rt11sd_map.py scan   <device-or-image> [--ini FILE]            read RT11SDIO.INI from the card (or FILE), print the mapping
  rt11sd_map.py make-ini <device-or-image>                       print an RT11SDIO.INI for the *.DSK files of the root directory
  rt11sd_map.py show   <device-or-image>                         print the boot record of sector 1
  rt11sd_map.py write  <device-or-image> --volume NAME.DSK       write the boot record (sector 1 only)
  rt11sd_map.py clear  <device-or-image>                         zero sector 1 (only if it holds a boot record)

Standard library only (Linux, macOS, Windows, WSL2). Only `write` and `clear` write, and only to sector 1, after the confirmation
(--yes skips it; a regular file, an image, needs none). Everything else opens the target read only.
"""
import argparse
import os
import re
import stat
import struct
import sys

SECTOR = 512
MAX_BLOCKS = 65535            # block numbers of RT-11 are 16 bit
MAX_UNITS = 8
MAX_NAME = 30                 # longest name that SD_SCAN handles
EOC = 0xFFFFFFF8              # FAT entries from here on end a chain
MAGIC = b'RT11SDBT'
HOME_ID_OFFSET = 0o760        # "DECRT11A" in the home block (block 1) of an RT-11 volume


GPT_MSG = ('this card has a GPT partition table (protective MBR, type EE): the RT-11 SD handler needs an MBR with the exFAT volume as '
           'partition 1, and sector 1, which holds the boot record, is the GPT header on a GPT disk')


class MapError(Exception):
    """A reason why a card, a file or the INI cannot be used."""


class Card:
    """Sector reader on a device or an image; opens read only unless write access is asked for."""

    def __init__(self, path, writable=False):
        self.path = path
        self.writable = writable
        self.f = open(path, 'r+b' if writable else 'rb', buffering=0)
        mode = os.fstat(self.f.fileno()).st_mode
        self.is_image = stat.S_ISREG(mode)
        try:
            self.f.seek(0, os.SEEK_END)
            self.sectors = self.f.tell() // SECTOR
        except OSError:
            self.sectors = None

    def read(self, lba, count=1):
        self.f.seek(lba * SECTOR)
        data = b''
        want = count * SECTOR
        while len(data) < want:
            chunk = self.f.read(want - len(data))
            if not chunk:
                raise MapError('read past the end of %s at sector %d' % (self.path, lba))
            data += chunk
        return data

    def write_sector(self, lba, data):
        if not (self.writable and lba == 1 and len(data) == SECTOR):
            raise MapError('internal error: only sector 1 may be written')
        self.f.seek(lba * SECTOR)
        self.f.write(data)
        try:
            self.f.flush()
            os.fsync(self.f.fileno())
        except OSError:
            pass

    def close(self):
        self.f.close()


def mbr_partitions(sector0):
    """[(type, start, sectors)] of the four entries; the signature is checked here."""
    if sector0[510:512] != b'\x55\xaa':
        raise MapError('sector 0 has no MBR signature 55AA')
    parts = []
    for i in range(4):
        e = sector0[446 + 16 * i:462 + 16 * i]
        ptype, start, size = e[4], struct.unpack_from('<I', e, 8)[0], struct.unpack_from('<I', e, 12)[0]
        parts.append((ptype, start, size))
    if any(t == 0xEE for t, _, _ in parts):
        raise MapError(GPT_MSG)
    return parts


class ExFat:
    """The exFAT volume that starts at the sector `base` of the card (offsets of the boot sector are relative to it)."""

    def __init__(self, card, base):
        self.card, self.base = card, base
        b = card.read(base)
        if b[3:11] != b'EXFAT   ':
            raise MapError('partition 1 is not exFAT (no "EXFAT   " at byte 3 of its first sector)')
        if b[510:512] != b'\x55\xaa':
            raise MapError('the boot sector of the exFAT volume has no signature 55AA')
        self.bps_shift = b[108]
        self.spc_shift = b[109]
        if self.bps_shift != 9:
            raise MapError('sector size %d, only 512 is supported' % (1 << self.bps_shift))
        if self.spc_shift > 25 - 9:
            raise MapError('cluster size shift %d is not valid' % self.spc_shift)
        (self.fat_off, self.fat_len, self.heap_off, self.clusters, self.root) = struct.unpack_from('<IIIII', b, 80)
        self.nfats = b[110]
        self.cluster_sectors = 1 << self.spc_shift
        self.cluster_bytes = self.cluster_sectors * SECTOR
        if not 2 <= self.root < self.clusters + 2:
            raise MapError('the root directory cluster %d is outside the volume' % self.root)
        self._fat_cache = {}
        self.warnings = []

    def cluster_lba(self, c):
        return self.base + self.heap_off + ((c - 2) << self.spc_shift)

    def fat(self, c):
        """The FAT entry of the cluster c (32 bit)."""
        sec, idx = divmod(c * 4, SECTOR)
        if sec >= self.fat_len:
            raise MapError('cluster %d is outside the FAT' % c)
        if sec not in self._fat_cache:
            if len(self._fat_cache) > 8:
                self._fat_cache.clear()
            self._fat_cache[sec] = self.card.read(self.base + self.fat_off + sec)
        return struct.unpack_from('<I', self._fat_cache[sec], idx)[0]

    def chain(self, first, limit=None):
        """The clusters of a FAT chain (the root directory, a file without NoFatChain)."""
        out, c = [], first
        while True:
            if not 2 <= c < self.clusters + 2:
                raise MapError('FAT chain leaves the volume at cluster %d' % c)
            out.append(c)
            if len(out) > self.clusters:
                raise MapError('FAT chain loops')
            nxt = self.fat(c)
            if nxt >= EOC:
                return out
            c = nxt

    def file_clusters(self, first, length, nofatchain):
        n = max(1, -(-length // self.cluster_bytes))
        if nofatchain:
            if first + n > self.clusters + 2:
                raise MapError('the clusters of the file leave the volume')
            return list(range(first, first + n))
        return self.chain(first)

    def read_clusters(self, clusters, length):
        data = b''.join(self.card.read(self.cluster_lba(c), self.cluster_sectors) for c in clusters)
        return data[:length]

    def root_entries(self):
        """The 32-byte entries of the root directory up to the end marker 00."""
        for c in self.chain(self.root):
            d = self.card.read(self.cluster_lba(c), self.cluster_sectors)
            for i in range(0, len(d), 32):
                if d[i] == 0:
                    return
                yield d[i:i + 32]

    def root_files(self):
        """The files (entry sets 85 + C0 + C1...) of the root directory: name, attributes, flags, valid, first, length."""
        out, pend = [], None
        for e in self.root_entries():
            t = e[0]
            if t == 0x85 and e[1] >= 2:
                pend = {'secondary': e[1], 'attr': struct.unpack_from('<H', e, 4)[0], 'name': '', 'stream': None, 'seen': 0, 'nchars': 0}
            elif t == 0xC0 and pend is not None and pend['stream'] is None:
                pend['stream'], pend['nchars'] = e, e[3]
                pend['seen'] += 1
            elif t == 0xC1 and pend is not None and pend['stream'] is not None:
                for u in struct.unpack_from('<15H', e, 2):
                    if len(pend['name']) < pend['nchars']:
                        pend['name'] += chr(u) if not 0xD800 <= u <= 0xDFFF else '\ufffd'
                pend['seen'] += 1
            else:
                pend = None             # a deleted entry, a bitmap / up-case / label entry, or an entry out of order
            if pend is not None and pend['seen'] == pend['secondary']:
                s = pend['stream']
                out.append({'name': pend['name'], 'attr': pend['attr'], 'flags': s[1],
                            'valid': struct.unpack_from('<Q', s, 8)[0], 'first': struct.unpack_from('<I', s, 20)[0],
                            'length': struct.unpack_from('<Q', s, 24)[0]})
                pend = None
        return out

    def find(self, name):
        want = ascii_key(name)
        for f in self.root_files():
            if not f['attr'] & 0x10 and ascii_key(f['name']) == want:
                return f
        return None

    def read_file(self, f):
        if f['length'] > 1 << 20:
            raise MapError('%s is larger than 1 MB, not an INI file' % f['name'])
        nofat = bool(f['flags'] & 2)
        return self.read_clusters(self.file_clusters(f['first'], f['length'], nofat), f['length'])

    def contiguous(self, f):
        """True when the file occupies consecutive clusters (NoFatChain, or a FAT chain that is first, first+1, ...)."""
        if f['flags'] & 2:
            self.file_clusters(f['first'], f['length'], True)      # the range check
            return True
        n = -(-f['length'] // self.cluster_bytes)
        ch = self.chain(f['first'])
        return len(ch) == n and all(b == a + 1 for a, b in zip(ch, ch[1:]))


def ascii_key(name):
    """Case-insensitive ASCII comparison key: a character outside ASCII never equals an INI character."""
    return ''.join(c.upper() if ord(c) < 128 else '\ufffd' for c in name)


def open_volume(card):
    """(partitions, ExFat) of a card; every refusal is a MapError with the reason. The boot sector decides, not the type byte of
    the MBR: 07 is the usual type of exFAT, but some tools write 0C (seen on a card formatted for this project); any other
    type with an exFAT boot sector is accepted and noted in vol.warnings."""
    parts = mbr_partitions(card.read(0))
    if card.read(1)[:8] == b'EFI PART':
        raise MapError(GPT_MSG)
    ptype, start, size = parts[0]
    if ptype == 0 or size == 0:
        raise MapError('partition 1 of the MBR is empty')
    if start < 2:
        raise MapError('partition 1 starts at sector %d: sector 1 would belong to it' % start)
    vol = ExFat(card, start)
    vol.warnings = []
    if ptype != 0x07:
        vol.warnings.append('partition 1 has type %02X (07 is usual for exFAT); its boot sector is exFAT, so it is used' % ptype)
    return parts, vol


def parse_ini(text):
    """[(unit, name, readonly)]; all or nothing: the first error raises MapError with the line number."""
    units = {}
    for n, raw in enumerate(text.replace('\r', '').split('\n'), 1):
        line = raw.split(';', 1)[0].strip().replace('\x1a', '')
        if not line:
            continue
        m = re.fullmatch(r'SD([0-7])\s*=\s*([^,=\s]+)\s*(?:,\s*(RO))?', line, re.I)
        if not m:
            raise MapError('RT11SDIO.INI line %d: syntax error: %r' % (n, raw.strip()))
        unit, name = int(m.group(1)), m.group(2)
        if not name.isascii():
            raise MapError('RT11SDIO.INI line %d: the name is not ASCII' % n)
        if len(name) > MAX_NAME:
            raise MapError('RT11SDIO.INI line %d: the name is longer than %d characters' % (n, MAX_NAME))
        if unit in units:
            raise MapError('RT11SDIO.INI line %d: SD%d is defined twice' % (n, unit))
        units[unit] = (name, bool(m.group(3)))
    return [(u,) + units[u] for u in sorted(units)]


def map_units(vol, ini_units):
    """The mapping: [{unit, name, ro, start, blocks, problem, warnings}]; a unit that cannot be mapped has a problem text."""
    out = []
    for unit, name, ro in ini_units:
        r = {'unit': unit, 'name': name, 'ro': ro, 'start': None, 'blocks': 0, 'problem': None, 'warnings': []}
        out.append(r)
        f = vol.find(name)
        if f is None:
            r['problem'] = 'file not found'
            continue
        if f['length'] == 0:
            r['problem'] = 'file is empty'
            continue
        if f['length'] >= 1 << 32:
            r['problem'] = 'file is larger than 4 GB, not a RT-11 volume'
            continue
        if not 2 <= f['first'] < vol.clusters + 2:
            r['problem'] = 'first cluster %d is outside the volume' % f['first']
            continue
        try:
            contiguous = vol.contiguous(f)
        except MapError as e:
            r['problem'] = 'FAT chain: %s' % e
            continue
        if not contiguous:
            r['problem'] = 'file is fragmented, not mapped'
            continue
        blocks = f['length'] // SECTOR
        if f['length'] % SECTOR:
            r['warnings'].append('size %d is not a multiple of 512, the last %d bytes are ignored' % (f['length'], f['length'] % SECTOR))
        if blocks == 0:
            r['problem'] = 'file is smaller than one block'
            continue
        if blocks > MAX_BLOCKS:
            r['warnings'].append('%d blocks: only the first %d are mapped' % (blocks, MAX_BLOCKS))
            blocks = MAX_BLOCKS
        if f['valid'] != f['length']:
            r['warnings'].append('ValidDataLength %d differs from DataLength %d (a sparse file?): the host sees zeros beyond the valid part' % (f['valid'], f['length']))
        r['start'], r['blocks'] = vol.cluster_lba(f['first']), blocks
        if blocks >= 2:
            home = vol.card.read(r['start'] + 1)
            if home[HOME_ID_OFFSET:HOME_ID_OFFSET + 8] != b'DECRT11A':
                r['warnings'].append('block 1 has no DECRT11A at offset 0760: not initialised by RT-11 yet? (mapped anyway)')
    return out


def format_unit(r):
    if r['problem']:
        return 'SD%d: %-12s %s' % (r['unit'], r['name'], r['problem'])
    return 'SD%d: %-12s LBA %08X  %d blocks%s' % (r['unit'], r['name'], r['start'], r['blocks'], '  RO' if r['ro'] else '')


# ---- the boot record of section 8 (sector 1) ----

def make_record(start, blocks, flags=0):
    if not 1 <= blocks <= MAX_BLOCKS:
        raise MapError('SIZE %d is not 1 .. %d' % (blocks, MAX_BLOCKS))
    body = MAGIC + struct.pack('<HHIHH', 1, flags, start, blocks, 0)
    words = struct.unpack('<10H', body)
    check = (-sum(words)) & 0xFFFF
    return (body + struct.pack('<H', check)).ljust(SECTOR, b'\0')


def parse_record(sector):
    """(version, flags, start, blocks) of a valid record, None for a sector without the magic; MapError for a damaged one."""
    if sector[:8] != MAGIC:
        return None
    if sum(struct.unpack('<11H', sector[:22])) & 0xFFFF:
        raise MapError('boot record: the checksum is wrong')
    ver, flags, start, blocks, zero, _ = struct.unpack_from('<HHIHHH', sector, 8)
    if ver != 1 or zero or not 1 <= blocks <= MAX_BLOCKS or any(sector[22:]):
        raise MapError('boot record: version %d, size %d or the tail is not valid' % (ver, blocks))
    return ver, flags, start, blocks


def describe_card(card):
    lines = ['%s: %s' % (card.path, ('%d sectors, %.1f MB' % (card.sectors, card.sectors * SECTOR / 1e6)) if card.sectors else 'size unknown')]
    for i, (t, s, n) in enumerate(mbr_partitions(card.read(0)), 1):
        lines.append('  partition %d: type %02X, start %d, %d sectors' % (i, t, s, n))
    return '\n'.join(lines)


def cmd_scan(a):
    card = Card(a.target)
    parts, vol = open_volume(card)
    for w in vol.warnings:
        print('warning:', w)
    if a.ini:
        text = open(a.ini, encoding='ascii', errors='replace').read()
    else:
        f = vol.find('RT11SDIO.INI')
        if f is None:
            raise MapError('RT11SDIO.INI not found in the root directory')
        text = vol.read_file(f).decode('latin-1')
    ini = parse_ini(text)
    bad = 0
    for r in map_units(vol, ini):
        print(format_unit(r))
        for w in r['warnings']:
            print('  warning:', w)
        bad += r['problem'] is not None
    return 1 if bad else 0


def cmd_make_ini(a):
    card = Card(a.target)
    parts, vol = open_volume(card)
    n = 0
    for f in vol.root_files():
        if f['attr'] & 0x10 or not f['name'].upper().endswith('.DSK'):
            continue
        if n >= MAX_UNITS:
            print('; more than %d volume files: the rest is not listed' % MAX_UNITS)
            break
        print('SD%d=%s%s' % (n, f['name'].upper(), '' if vol.contiguous(f) else '        ; FRAGMENTED, will not map'))
        n += 1
    return 0


def cmd_show(a):
    card = Card(a.target)
    print(describe_card(card))
    rec = parse_record(card.read(1))
    if rec is None:
        print('sector 1: no boot record')
    else:
        print('sector 1: boot record version %d, flags %04X%s, START LBA %d (%08X), %d blocks' % (rec[0], rec[1], ' (read only)' if rec[1] & 1 else '', rec[2], rec[2], rec[3]))
    return 0


def confirm(card, what, yes):
    print(describe_card(card))
    print(what)
    if yes or card.is_image:
        return True
    return input('Write it? Type "yes": ').strip() == 'yes'


def check_sector1_free(card, force):
    """Sector 1 may be overwritten when it is zero or an earlier record (or with --force)."""
    s1 = card.read(1)
    if any(s1) and parse_record_quiet(s1) is None and not force:
        raise MapError('sector 1 is not empty and not a boot record (--force overrides)')


def parse_record_quiet(sector):
    try:
        return parse_record(sector) if sector[:8] == MAGIC else None
    except MapError:
        return True        # a damaged record is still ours


def cmd_write(a):
    card = Card(a.target, writable=not a.dry_run)
    parts, vol = open_volume(card)
    for w in vol.warnings:
        print('warning:', w)
    f = vol.find(a.volume)
    if f is None:
        raise MapError('%s not found in the root directory' % a.volume)
    r = map_units(vol, [(0, a.volume, a.read_only)])[0]
    if r['problem']:
        raise MapError('%s: %s' % (a.volume, r['problem']))
    check_sector1_free(card, a.force)
    for w in r['warnings']:
        print('warning:', w)
    rec = make_record(r['start'], r['blocks'], 1 if a.read_only else 0)
    what = 'Sector 1 (only) gets the boot record: %s -> START LBA %d (%08X), %d blocks' % (a.volume, r['start'], r['start'], r['blocks'])
    if a.dry_run:
        print(describe_card(card))
        print(what, '(dry run, nothing written)')
        return 0
    if not confirm(card, what, a.yes):
        print('not written')
        return 1
    card.write_sector(1, rec)
    print('written; read back:', 'ok' if card.read(1) == rec else 'DIFFERENT')
    return 0


def cmd_clear(a):
    card = Card(a.target, writable=True)
    s1 = card.read(1)
    if parse_record_quiet(s1) is None:
        print('sector 1 holds no boot record: nothing to clear' if any(s1) else 'sector 1 is already zero')
        return 0
    if not confirm(card, 'Sector 1 (only) is set to zero.', a.yes):
        print('not written')
        return 1
    card.write_sector(1, bytes(SECTOR))
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest='cmd', required=True)
    for name, fn in (('scan', cmd_scan), ('make-ini', cmd_make_ini), ('show', cmd_show), ('write', cmd_write), ('clear', cmd_clear)):
        s = sub.add_parser(name)
        s.add_argument('target', help='card device or image file')
        s.set_defaults(fn=fn)
        if name == 'scan':
            s.add_argument('--ini', help='use this INI file instead of RT11SDIO.INI on the card')
        if name == 'write':
            s.add_argument('--volume', required=True, help='volume file in the root directory, e.g. RT11A.DSK')
            s.add_argument('--read-only', action='store_true', help='flag the unit read only')
            s.add_argument('--dry-run', action='store_true', help='read only, show what would be written')
            s.add_argument('--force', action='store_true', help='overwrite a sector 1 that is not empty')
        if name in ('write', 'clear'):
            s.add_argument('--yes', action='store_true', help='no confirmation')
    a = p.parse_args(argv)
    try:
        return a.fn(a)
    except MapError as e:
        print('rt11sd_map: %s' % e, file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
