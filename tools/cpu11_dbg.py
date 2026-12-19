#!/usr/bin/env python3
"""cpu11_dbg - a light command line debugger for the PDP-11 SoCs, a client of the GDB protocol (docs/gdb-plan.md, appendix A).

    cpu11_dbg.py [HOST:PORT]          connect to cpu11_gdb.py (default 127.0.0.1:3333), then type commands; `help` lists them

Numbers are octal, as on the PDP-11; 0x... is hex, 0d... decimal. It is not GDB: no symbols, no expressions. Disassembly needs
`pdp11-aout-objdump` (the docker image of the repository has it).
"""
import cmd
import os
import shutil
import subprocess
import sys
import tempfile

import rsp_client


def num(text):
    text = text.strip().lower()
    if text.startswith("0x"):
        return int(text[2:], 16)
    if text.startswith("0d"):
        return int(text[2:], 10)
    return int(text, 8)


def parse_lda(data):
    """Absolute loader format: blocks `01 00 count(2) addr(2) data checksum`, a block of 6 bytes is the end (its address is the start, odd = none).
    Returns ([(addr, bytes)], start or None)."""
    blocks, i, start = [], 0, None
    data = bytes(data)
    while i < len(data):
        if data[i] == 0:                                  # leader
            i += 1
            continue
        if data[i] != 1 or i + 6 > len(data) or data[i + 1] != 0:
            raise ValueError("bad block at offset %d" % i)
        count = data[i + 2] | (data[i + 3] << 8)
        addr = data[i + 4] | (data[i + 5] << 8)
        if count < 6 or i + count + 1 > len(data):
            raise ValueError("bad block length at offset %d" % i)
        if sum(data[i:i + count + 1]) & 0xFF:
            raise ValueError("bad checksum of the block at offset %d" % i)
        if count == 6:
            start = None if addr & 1 else addr
            break
        blocks.append((addr, data[i + 6:i + count]))
        i += count + 1
    return blocks, start


class Shell(cmd.Cmd):
    prompt = "(pdp11) "

    def __init__(self, client, out=None):
        super().__init__(stdout=out)
        self.c = client
        self.use_rawinput = out is None

    def p(self, text=""):
        print(text, file=self.stdout)

    def _regline(self, regs=None):
        r = regs or self.c.regs()
        return " ".join("%s=%06o" % (n, r[n]) for n in rsp_client.REG_NAMES)

    def _stop(self, st):
        what = {"watch": "write watchpoint", "rwatch": "read watchpoint", "awatch": "access watchpoint", "hwbreak": "breakpoint"}.get(st["kind"])
        text = "stopped (signal %d)" % st["signal"] + (", %s at %06o" % (what, st["addr"]) if st["addr"] is not None else (", " + what if what else ""))
        self.p(text)
        self.p(self._regline())

    def onecmd(self, line):
        try:
            return super().onecmd(line)
        except (ValueError, IndexError) as e:
            self.p("bad arguments: %s" % e)
        except rsp_client.RemoteError as e:
            self.p("the target answered %s (E02 bus error, E03 the CPU is running, E05 I/O page, E06 no free comparator)" % e.code)
        except (rsp_client.RspError, TimeoutError) as e:
            self.p("error: %s" % e)

    # -- commands ---------------------------------------------------------------------------------------
    def do_regs(self, arg):
        """regs: show R0..R5, SP, PC, PS (octal)"""
        self.p(self._regline())

    def do_set(self, arg):
        """set REG VALUE: set a register, for example `set r0 1000` or `set pc 2000`"""
        name, value = arg.split()
        if name.lower() not in rsp_client.REG_NAMES:
            raise ValueError("no register %s" % name)
        self.c.set_reg(name.lower(), num(value))

    def do_x(self, arg):
        """x ADDR [COUNT] [b]: dump COUNT words (default 8), or bytes with `b`"""
        parts = arg.split()
        addr, count = num(parts[0]), num(parts[1]) if len(parts) > 1 else 8
        size = 1 if len(parts) > 2 and parts[2] == "b" else 2
        data = self.c.read_mem(addr, count * size)
        per = 8 if size == 2 else 16
        for i in range(0, count, per):
            chunk = data[i * size:(i + per) * size]
            vals = [int.from_bytes(chunk[j:j + size], "little") for j in range(0, len(chunk), size)]
            self.p("%06o: " % (addr + i * size) + " ".join(("%06o" if size == 2 else "%03o") % v for v in vals))

    def do_load(self, arg):
        """load FILE [ADDR]: write an absolute loader file (.lda) or a raw binary (needs ADDR) into the target; sets the PC from an .lda"""
        parts = arg.split()
        with open(parts[0], "rb") as f:
            data = f.read()
        if parts[0].lower().endswith(".lda"):
            blocks, start = parse_lda(data)
            for addr, chunk in blocks:
                self.c.write_mem(addr, chunk)
            self.p("%d block(s), %d bytes" % (len(blocks), sum(len(b) for _, b in blocks)))
            if start is not None:
                self.c.set_reg("pc", start)
                self.p("pc = %06o" % start)
        else:
            self.c.write_mem(num(parts[1]), data)
            self.p("%d bytes at %06o" % (len(data), num(parts[1])))

    def do_break(self, arg):
        """break ADDR: a hardware breakpoint (four comparators in all)"""
        self.c.set_break(num(arg))

    def do_delete(self, arg):
        """delete ADDR: remove the hardware breakpoint at ADDR"""
        self.c.clear_break(num(arg))

    def do_watch(self, arg):
        """watch ADDR [LEN]: stop when the target writes at ADDR (LEN a power of two, default 2)"""
        self._watch(arg, "w")

    def do_rwatch(self, arg):
        """rwatch ADDR [LEN]: stop when the target reads at ADDR"""
        self._watch(arg, "r")

    def do_awatch(self, arg):
        """awatch ADDR [LEN]: stop on any access at ADDR"""
        self._watch(arg, "a")

    def _watch(self, arg, kind):
        parts = arg.split()
        self.c.set_watch(num(parts[0]), kind, num(parts[1]) if len(parts) > 1 else 2)

    def do_unwatch(self, arg):
        """unwatch ADDR [LEN] [w|r|a]: remove a watchpoint (default kind w)"""
        parts = arg.split()
        self.c.clear_watch(num(parts[0]), parts[2] if len(parts) > 2 else "w", num(parts[1]) if len(parts) > 1 else 2)

    def do_step(self, arg):
        """step [N]: execute N instructions (default 1)"""
        for _ in range(num(arg) if arg.strip() else 1):
            st = self.c.step()
        self._stop(st)

    def do_cont(self, arg):
        """cont: run until a breakpoint, a watchpoint or Ctrl-C"""
        self.c.cont_nowait()
        try:
            st = self.c.wait_stop(timeout=3600)
        except KeyboardInterrupt:
            self.c.interrupt()
            st = self.c.wait_stop(timeout=5)
        self._stop(st)

    def do_disasm(self, arg):
        """disasm ADDR [N]: disassemble N words (default 8) with pdp11-aout-objdump"""
        parts = arg.split()
        addr, n = num(parts[0]), num(parts[1]) if len(parts) > 1 else 8
        tool = shutil.which("pdp11-aout-objdump")
        if not tool:
            self.p("pdp11-aout-objdump not found (it is in the docker image of the repository: docker/run_noble.sh)")
            return
        data = self.c.read_mem(addr, 2 * n)
        with tempfile.NamedTemporaryFile(suffix=".bin", delete=False) as f:
            f.write(data)
        try:
            out = subprocess.run([tool, "-D", "-b", "binary", "-m", "pdp11", "--adjust-vma=0x%x" % addr, f.name],
                                 capture_output=True, text=True, timeout=20)
            self.p(out.stdout.split("<.data>:", 1)[-1].strip("\n") if "<.data>:" in out.stdout else out.stdout + out.stderr)
        finally:
            os.unlink(f.name)

    def do_detach(self, arg):
        """detach: let the program run and disconnect"""
        self.c.detach()
        return True

    def do_quit(self, arg):
        """quit: leave (the target stays stopped)"""
        return True

    do_EOF = do_quit


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    host, _, port = (argv[0] if argv else "127.0.0.1:3333").rpartition(":")
    try:
        client = rsp_client.RspClient.connect(host or "127.0.0.1", int(port))
    except OSError as e:
        print("cannot connect to %s:%s: %s" % (host or "127.0.0.1", port, e), file=sys.stderr)
        return 2
    client.supported()
    sh = Shell(client)
    print("connected; the target is stopped.  " + sh._regline())
    sh.cmdloop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
