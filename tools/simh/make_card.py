#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""make_card.py - a card image for the SIMH model of wb_sdio (tools/simh/README.md): an MBR, an exFAT partition 1 of type 07 at sector 2048, volume files
(contiguous, a byte pattern in the first clusters, zero after) and RT11SDIO.INI. Uses mkfs.exfat (exfatprogs: MKFS_EXFAT or the PATH) and the image builder of test_rt11sd_map.py.
  make_card.py OUT.img [--mb 64] [--volume NAME.DSK:BLOCKS ...] [--ini 'SD0=NAME.DSK']"""
import argparse, os, sys, tempfile
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import test_rt11sd_map as t


def main():
    a = argparse.ArgumentParser()
    a.add_argument('out')
    a.add_argument('--mb', type=int, default=64)
    a.add_argument('--cluster', type=int, default=32768)
    a.add_argument('--volume', action='append', default=[], help='NAME.DSK:BLOCKS (contiguous)')
    a.add_argument('--ini', default='')
    a.add_argument('--fragment', action='append', default=[], help='NAME.DSK:BLOCKS, scattered clusters (not mappable)')
    a.add_argument('--start', type=int, default=2048)
    args = a.parse_args()
    if not t.MKFS:
        sys.exit('mkfs.exfat not found: set MKFS_EXFAT')
    d = tempfile.mkdtemp(prefix='mkcard_')
    pp = os.path.join(d, 'part.img')
    p = t.Part(pp, args.mb, args.cluster)
    for v in args.volume:
        name, blocks = v.split(':')
        p.add_file(name, int(blocks) * 512, 'nofat', home=False)
    for v in args.fragment:
        name, blocks = v.split(':')
        p.add_file(name, int(blocks) * 512, 'frag', home=False)
    if args.ini:
        data = (args.ini.replace('\\n', '\n') + '\n').encode('ascii')
        p.add_file('RT11SDIO.INI', len(data), 'nofat', data=data)
    p.close()
    t.make_card(args.out, pp, args.start)
    os.remove(pp)
    os.rmdir(d)
    print('%s: %d MB card, partition 1 at %d' % (args.out, args.mb + args.start * 512 // (1 << 20), args.start))


main()
