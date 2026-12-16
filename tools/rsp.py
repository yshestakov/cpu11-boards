#!/usr/bin/env python3
"""rsp - framing of the GDB Remote Serial Protocol (docs/gdb-plan.md).

A packet is `$` data `#` checksum, the checksum is the sum of the data bytes modulo 256 as two hex digits. The receiver answers `+`
(good) or `-` (bad checksum, send again). A `0x03` byte outside a packet is the interrupt (Ctrl-C). In the data `#`, `$` and `}`
are escaped as `}` and the byte xor 0x20, and `*` is the run-length marker (`X*N` repeats `X` N - 29 more times): the encoder escapes
the markers, the decoder undoes both.

Pure code, no I/O: `PacketParser.feed(bytes)` gives events, `encode(data)` gives the bytes to send.
"""

INTERRUPT = 0x03


def checksum(data):
    return sum(data) & 0xFF


def escape(data):
    """Escape `#`, `$`, `}` and `*` in the data of a packet."""
    out = bytearray()
    for b in bytes(data):
        if b in (0x23, 0x24, 0x7D, 0x2A):
            out.append(0x7D)
            out.append(b ^ 0x20)
        else:
            out.append(b)
    return bytes(out)


def unescape(data):
    """Undo the escape and the run-length encoding of a received packet body."""
    out = bytearray()
    i = 0
    data = bytes(data)
    while i < len(data):
        b = data[i]
        if b == 0x7D:                                     # escape
            if i + 1 >= len(data):
                raise ValueError("escape at the end of the packet")
            out.append(data[i + 1] ^ 0x20)
            i += 2
        elif b == 0x2A:                                   # run length: the previous byte, N - 29 more times
            if not out or i + 1 >= len(data):
                raise ValueError("bad run-length encoding")
            count = data[i + 1] - 29
            if count < 0:
                raise ValueError("bad run-length count")
            out.extend(bytes([out[-1]]) * count)
            i += 2
        else:
            out.append(b)
            i += 1
    return bytes(out)


def encode(data):
    """The bytes of a packet with this data (a str is encoded as ASCII)."""
    if isinstance(data, str):
        data = data.encode("ascii")
    body = escape(data)
    return b"$" + body + b"#" + ("%02x" % checksum(body)).encode("ascii")


class PacketParser:
    """Stream decoder. feed() returns a list of events:

        ("packet", data)      a packet with a good checksum, escape and run-length decoded
        ("badsum", raw)       a packet with a bad checksum (the receiver sends `-`)
        ("ack",) / ("nack",)  `+` / `-` outside a packet
        ("interrupt",)        0x03 outside a packet
    Other bytes between packets are ignored, as the protocol says.
    """

    def __init__(self):
        self.buf = bytearray()
        self.state = "idle"                               # idle, data, sum1, sum2
        self.sum_chars = b""

    def feed(self, data):
        events = []
        for b in bytes(data):
            if self.state == "idle":
                if b == 0x24:                             # $
                    self.buf = bytearray()
                    self.state = "data"
                elif b == 0x2B:
                    events.append(("ack",))
                elif b == 0x2D:
                    events.append(("nack",))
                elif b == INTERRUPT:
                    events.append(("interrupt",))
            elif self.state == "data":
                if b == 0x23:                             # #
                    self.state = "sum1"
                    self.sum_chars = b""
                elif b == 0x24:                           # a new packet starts: the old one was cut
                    self.buf = bytearray()
                else:
                    self.buf.append(b)
            else:                                         # the two checksum digits
                self.sum_chars += bytes([b])
                if len(self.sum_chars) == 2:
                    self.state = "idle"
                    raw = bytes(self.buf)
                    try:
                        want = int(self.sum_chars.decode("ascii"), 16)
                    except ValueError:
                        want = -1
                    if want != checksum(raw):
                        events.append(("badsum", raw))
                    else:
                        try:
                            events.append(("packet", unescape(raw)))
                        except ValueError:
                            events.append(("badsum", raw))
        return events


def hex_bytes(data):
    return bytes(data).hex()


def u16_le_hex(value):
    """A 16 bit register as 4 hex digits, low byte first (the `g` layout)."""
    return "%02x%02x" % (value & 0xFF, (value >> 8) & 0xFF)


def parse_u16_le_hex(text):
    if len(text) != 4:
        raise ValueError("a 16 bit register is 4 hex digits")
    return int(text[0:2], 16) | (int(text[2:4], 16) << 8)
