#!/usr/bin/env python3
"""mkrom - a binary image to a $readmemh file for wb_bootrom: one 16-bit word per line (hex), the low byte first in the image."""
import sys


def words(data, size_words):
    if len(data) % 2:
        data += b"\0"
    if len(data) // 2 > size_words:
        raise ValueError("the image has %d words, the ROM %d" % (len(data) // 2, size_words))
    ws = [data[i] | data[i + 1] << 8 for i in range(0, len(data), 2)]
    return ws + [0] * (size_words - len(ws))


if __name__ == "__main__":
    src, dst, size = sys.argv[1], sys.argv[2], int(sys.argv[3], 0)
    ws = words(open(src, "rb").read(), size)
    with open(dst, "w") as f:
        f.write("// %s: %d words of %s, made by mkrom.py\n" % (dst.split("/")[-1], size, src.split("/")[-1]))
        f.write("".join("%04X\n" % w for w in ws))
