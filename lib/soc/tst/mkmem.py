#!/usr/bin/env python3
"""mkmem.py a.out out.mem - the text of an a.out (linked at 0) as an srecord style image: @word-address and 14 words per line"""
import struct, sys
d = open(sys.argv[1], 'rb').read()
magic, text, data = struct.unpack('<3H', d[:6])
img = d[16:16 + text + data]
if len(img) % 2: img += b'\0'
words = struct.unpack('<%dH' % (len(img) // 2), img)
with open(sys.argv[2], 'w') as f:
    f.write("/* %s, made by mkmem.py from an a.out: @word-address and 16-bit hex words */\n" % sys.argv[2].split('/')[-1])
    for i in range(0, len(words), 14):
        f.write("@%08X %s\n" % (i, " ".join("%04X" % w for w in words[i:i + 14])))
