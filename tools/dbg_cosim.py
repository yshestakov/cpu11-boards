#!/usr/bin/env python3
"""dbg_cosim - the host software talks to the RTL of wb_dbg in a simulation (lib/soc/tb/wb_soc_dbg_cosim_tb.v).

`CoSim` starts the simulation (`vvp`) of the FuseSoC target `sim_vm2_dbg_cosim` and gives a file descriptor that behaves like the PTY of the
mux channel: the bytes written to it go into the receiver of the module, the bytes the module sends can be read. The simulation advances in steps
of a few hundred clocks while the host works, so the time of the simulated CPU is the time of the steps, not the wall clock; use long timeouts.

    with CoSim.start(build_dir) as sim:
        link = dbg_link.DebugLink(sim.fd, reg_timeout=5, mem_timeout=10)
"""
import os
import select
import socket
import subprocess
import threading


class CoSim:
    def __init__(self, vvp_cmd, cwd, quantum=300, idle_quantum=2000):
        self.quantum, self.idle_quantum = quantum, idle_quantum
        self.proc = subprocess.Popen(vvp_cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=0)
        self.host, self.dev = socket.socketpair()
        self.fd = self.host.fileno()
        self.cycles = 0
        self.active = 0
        self.stop = False
        self.error = None
        self.log = []
        self._wait_done()                                 # the testbench says DONE when it is ready
        self.thread = threading.Thread(target=self._loop, daemon=True)
        self.thread.start()

    @classmethod
    def start(cls, build_dir, name="yshestakov_wb_wb_soc_0.1.0", plusargs=(), **kw):
        return cls(["vvp", "-n", "-M.", name] + list(plusargs), build_dir, **kw)

    def _wait_done(self):
        out = []
        while True:
            line = self.proc.stdout.readline()
            if not line:
                raise RuntimeError("the simulation ended: " + b"".join(self.log).decode(errors="replace")[-500:])
            line = line.strip()
            if line == b"DONE":
                return bytes(out)
            if line.startswith(b"TX "):
                if b"x" in line[3:].lower() or b"z" in line[3:].lower():
                    self.log.append(b"XTX " + line + b"\n")                       # kept for the diagnosis of a corrupt response
                text = line[3:].decode().lower().replace("x", "0").replace("z", "0")      # a register the program never wrote is X in a simulation
                out.append(int(text, 16))
            else:
                self.log.append(line + b"\n")

    def _loop(self):
        try:
            while not self.stop:
                data = b""
                r, _, _ = select.select([self.dev], [], [], 0)
                if r:
                    data = self.dev.recv(4096)
                if data:
                    self.active = 40                      # a request is being served: small steps, the answer comes soon
                n = self.quantum if self.active else self.idle_quantum
                self.active = max(0, self.active - 1)
                cmd = "%d %d %s\n" % (n, len(data), " ".join("%02x" % b for b in data))
                self.proc.stdin.write(cmd.encode())
                self.cycles += n
                out = self._wait_done()
                if out:
                    self.dev.sendall(out)
        except (OSError, RuntimeError, ValueError) as e:
            if not self.stop:
                self.error = e

    def close(self):
        self.stop = True
        self.thread.join(5)
        try:
            self.proc.stdin.close()
        except OSError:
            pass
        self.proc.kill()
        self.proc.wait()
        self.proc.stdout.close()
        self.host.close()
        self.dev.close()

    def __enter__(self):
        return self

    def __exit__(self, *a):
        self.close()


def build(root, fusesoc="fusesoc", cores_conf="fusesoc.conf", cwd=None, cpu="vm2", kind="cosim"):
    """Generate and compile the simulation of the SoC with the CPU `cpu` (vm2, vm3); kind "cosim" (the test program) or "loop"
    (the counting loop with fast line clock interrupts). Returns the build directory."""
    target = "sim_%s_dbg_%s" % (cpu, kind)
    subprocess.run([fusesoc, "--config", cores_conf, "run", "--build-root", root, "--target=" + target, "--setup", "--build", "yshestakov:wb:wb_soc"],
                   cwd=cwd, check=True, capture_output=True)
    return os.path.join(root, "yshestakov_wb_wb_soc_0.1.0", target + "-icarus")
