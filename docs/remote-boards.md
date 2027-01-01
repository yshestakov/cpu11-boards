# Boards on other hosts: remote programming, serial link and `cpu11_mux.py` over the network (proposal)

**Status: a proposal for review. Nothing in it is implemented.** Statements that were not tried on hardware here are marked *(to verify)*.

The boards of this repository (DE0, QA7, Tang Nano 9K and 20K) all hang on one host (`samar`), which also holds the builds. The aim is to plug boards into other
hosts on the LAN or a VPN, with Altera, Xilinx and Gowin parts, and still load a bitstream, reach the serial link and run the test tools from one place, without a
change in the rules: **a board is programmed, and a card written, only on an explicit request** (AGENTS.md).

## 1. What there is today

| Part | How it works now | Where it is |
|------|------------------|-------------|
| Altera (DE0) | `quartus_pgm` in the podman container of `q13.sh` (`--net=host`, `jtagd` lives and dies with the container); USB-Blaster | host with the cable |
| Xilinx (QA7) | `vivado -mode batch -source <target>_pgm.tcl`, the local `hw_server` starts on demand (`LD_LIBRARY_PATH` workaround) | host with the cable |
| Gowin (Nano 9K, 20K) | `openFPGALoader -b tangnano20k`; the build uses `gw_sh` (the Gowin programmer does not work) | host with the cable |
| Serial link | `cpu11_mux.py run <by-id> --baud N --channels 4 --link-dir DIR --pidfile DIR/pid`: one PTY per channel (`DIR/ch0 .. ch3`), `SIGUSR1/2` = warm / power reset request, `SIGHUP` = rewind the tape; the port is opened in one place (`serial.Serial(port, baud)`) | host with the board |
| Tools | `board_link_test.py`, `cpu11_dbg.py`, `cpu11_gdb.py`, `sdsrv.py`, `sdsrv_volume.py` open the PTYs | same host as the bridge |
| Builds | Vivado, Quartus (container), `gw_sh`, all on the one host | build host |

Everything works because the tools and the board share a host. Two facts decide how far that can be stretched.

## 2. The constraint: the protocols are stop-and-wait

`wb_sdsrv` (`sdsrv.py`), the debug module and the link test send a frame and wait for the answer. Measured on the QA7 (925000 baud): a frame round trip is **0.35 ms**, a card
block takes about 8 ms in 7 or 8 such round trips. The same tool over a network adds the round trip time of the network to every frame:

| Network | Round trip | Frame round trips per second | Block read (about 8 trips + wire time) |
|---------|-----------|------------------------------|-----------------------------------------|
| board on the host (now) | 0.35 ms | 2850 | 8 ms (64 KB/s) |
| LAN | 0.3 .. 1 ms | 1000 .. 2000 | 10 .. 14 ms |
| VPN | 10 .. 50 ms | 20 .. 100 | 100 .. 400 ms, **a volume of 10 MB takes an hour** |

So **the bridge and every stop-and-wait tool must run on the host that has the board; only commands, files and the console cross the network.** Tunnelling the raw
serial bytes to the build host is fine for a console and for ODT, not for `sdsrv_volume.py`.

## 3. Architecture

```mermaid
flowchart LR
    subgraph C["controller (this host or an agent)"]
        BO["boardctl (client)"]
        BLD["builds: Vivado, Quartus, gw_sh"]
    end
    subgraph H1["board host A (Altera)"]
        A1["boardctl (agent)"] --> A2["quartus_pgm / jtagd"]
        A1 --> A3["cpu11_mux.py + tools"]
    end
    subgraph H2["board host B (Xilinx)"]
        B1["boardctl (agent)"] --> B2["hw_server / vivado lab"]
        B1 --> B3["cpu11_mux.py + tools"]
    end
    subgraph H3["board host C (Gowin)"]
        G1["boardctl (agent)"] --> G2["openFPGALoader"]
        G1 --> G3["cpu11_mux.py + tools"]
    end
    BO -- "ssh (keys, forced command)" --> A1
    BO -- "ssh" --> B1
    BO -- "ssh" --> G1
    BLD -- "bitstream: scp / rsync, sha256" --> A1
    BLD --> B1
    BLD --> G1
```

- **Builds stay central.** The licences, the container and the big tools live on the build host. A board host gets a **bitstream file**, not a project.
- **A board host is thin:** the vendor *programmer* (not the IDE), `pyserial`, this repository's `tools/`, and one small agent script `boardctl`.
- **One transport: ssh.** No new daemon to secure. The controller runs `boardctl <board> <verb>` on the right host; the agent enforces the inventory, the lock and the rules.

## 4. Programming, vendor by vendor

What the board host needs, and what the network-native alternative would be.

| Vendor | Needed on the board host | Commands (run by the agent) | Network-native option | Notes |
|--------|--------------------------|-----------------------------|-----------------------|-------|
| Xilinx | Vivado Lab Edition or the stand-alone `hw_server` + `vivado -mode batch`; cable rules for udev | `vivado -mode batch -source pgm.tcl -tclargs <part> <file.bit>` | `hw_server -s tcp::3121` on the board host, `connect_hw_server -url HOST:3121` in the build host's Vivado *(to verify)*; XVC (TCP 2542) for a non-Xilinx cable | `hw_server` has **no authentication**: VPN or an ssh tunnel only. Loading the same Tcl as today keeps one code path |
| Altera | Quartus Prime Programmer (free, stand-alone) or the container of `q13.sh` | `quartus_pgm -c "USB-Blaster[N]" -m jtag -o "p;file.sof"` (the cable number is the USB port: list, never hard-code) | `jtagd` with a password: `jtagconfig --addserver HOST PASSWORD` on the client, cable name `HOST::USB-Blaster [N]` *(to verify)* | The remote `jtagd` password is clear text: tunnel it. With the container, `--net=host` already exposes port 1309 |
| Gowin | `openFPGALoader` (apt) and `libusb`/FTDI access; **no vendor tool** | `openFPGALoader -b tangnano20k <file.fs>` (`-f` for the flash: only on request) | openFPGALoader has an XVC client/server mode *(to verify)* | The build (`gw_sh`) stays on the build host; only the `.fs` moves |
| All | `openFPGALoader` alone | `openFPGALoader -b <board or -c cable> <file>` | | It lists the Xilinx FTDI/Digilent cables and the USB-Blaster. **Worth trying on the QA7 and DE0 as a uniform programmer** *(to verify per board)*; the vendor tool stays the reference |

Recommended: **copy the file and run the programmer on the board host** (every vendor, the same shape). The network-native servers (`hw_server`, `jtagd`, XVC) are
an optional second step for the day a board host must not hold any files. USB/IP (attach a remote USB cable to the build host) is vendor-independent, but JTAG is many small
transfers and breaks with latency: not recommended for programming.

## 5. `cpu11_mux.py` on the network

What it does now: opens one serial port, speaks the `wb_uart_mux` frames, makes PTYs, serves the paper tape (`--lda`), takes the reset requests as signals. Changes, in the
order of value:

| # | Change | Why | Effort |
|---|--------|-----|--------|
| 1 | The port argument may be a **URL**: `serial.serial_for_url` takes `rfc2217://host:port` and `socket://host:port`; `ser2net` or `python -m serial.tools.tcp_serial_redirect` on the board host | the one-line change at the place the port is opened; for a board whose bridge must run elsewhere (console, ODT). Not for stop-and-wait tools (section 2). `TCP_NODELAY`; RFC 2217 carries the baud rate, a raw socket does not | small |
| 2 | **`run --serve [HOST:]PORT`**: the bridge next to the board also listens: one TCP port per channel (`PORT+n`) and one **control port** (line protocol: `reset warm`, `reset power`, `rewind`, `status`, `pid`; a token) | replaces `kill -USR1 <pid>` for a remote controller; a console or a GDB stub can then be reached from anywhere; binds to `127.0.0.1` unless told | medium |
| 3 | **`attach HOST:PORT --link-dir DIR`**: a client that makes local PTYs and forwards them to the served ports | the existing tools work unchanged for everything that is not latency-bound | medium |
| 4 | `--lda FILE` from the controller: **push the tape** over the control port (or `boardctl` copies it first) | the tape has to be on the host that runs the bridge | small |
| 5 | Reconnect: a dropped network connection must not drop the serial side (the link stays synchronised; only the client reconnects) | VPNs drop | small |
| 6 | Names: `--link-dir DIR/<board>/`; the inventory gives the port, the baud rate and the channel count of each board | several boards on a host; `cpu11_mux.py run` defaults to 4 channels and must not be lowered for a bitstream with `PANEL = 1` (AGENTS.md) | small |

Not proposed: a bridge that forwards raw 925000-baud bytes to a distant tool for `sdsrv_volume.py` or the debugger test suite (section 2): run those next to the board with
`boardctl <board> run -- <command>`.

## 6. The inventory, the lock and the rules

An inventory file (YAML) on the controller, one entry per board:

```yaml
boards:
  qa7:   {host: samar, vendor: xilinx, part: xc7a35tftg256-1, cable: auto, serial: /dev/serial/by-id/usb-Silicon_Labs_CP2102_..., baud: 925000, channels: 4}
  de0:   {host: samar, vendor: altera, part: EP3C16, cable: "USB-Blaster[1-2]", serial: /dev/serial/by-id/usb-Prolific_..., baud: 458000, channels: 4}
  nano20k: {host: pi5, vendor: gowin, part: GW2AR-18C, cable: tangnano20k, serial: /dev/ttyUSB1, baud: 921600, channels: 1, note: "never open ttyUSB1 of the DE0 host"}
```

`boardctl <board> <verb>`: `list`, `status` (who holds it, what runs), `lock` / `unlock` (a lease with owner and time, `flock` on the board host, so two agents do not program the
same board), `program FILE` (refuses unless `--yes-program`, logs who and what), `flash` (a second flag), `bridge start|stop|reset`, `run -- CMD`, `cardwrite` (the same flags as
`sdsrv_volume.py --yes-write`). The agent script checks the **sha256** of the pushed file and refuses a file whose vendor does not match the board.
The rule "ask before programming" stays a rule of the controller: the agent only makes it possible to log and to enforce.

## 7. Security

| Risk | Measure |
|------|---------|
| JTAG is full control of a board and of what it drives | ssh keys per controller, `command=` restriction in `authorized_keys` to `boardctl`, no shell |
| `hw_server`, `jtagd`, `ser2net`, the served channels are unauthenticated or have a clear text password | never on an untrusted network: bind to `127.0.0.1` and use `ssh -L`, or bind to the VPN interface and firewall the rest |
| A card in a board holds the owner's data | writes need `--yes-write` and a backup file (already so); the agent logs the command line |
| Two users on one board | the lock lease; `status` shows the holder |

## 8. Phases and acceptance tests

| Phase | Work | Accepted when |
|-------|------|---------------|
| 0 | Inventory and `boardctl` for the existing host (`samar`): `list`, `status`, `program` for the QA7, DE0 and Nano boards with the tools that work today, `bridge start/stop/reset`, the lock | the same loads as the notes of this session, driven by `boardctl` only |
| 1 | A second host with one board per vendor (the `openFPGALoader` alternative tried on the Xilinx and Altera cables) | a bitstream of each vendor loaded from the controller, the link test 9/9 |
| 2 | `cpu11_mux.py`: the URL port (1), `--serve` and the control port (2), `attach` (3), the tape push (4), reconnect (5) | a console session and a reset from another host; the unit tests of `test_cpu11_mux.py` for the new options |
| 3 | `boardctl <board> run` for the tools next to the board (`sdsrv_volume.py`, `board_link_test.py`): paths, output, exit code | a volume written to a card through a remote board host, verified |
| 4 | Optional: `hw_server` / `jtagd` / XVC as the native remote programmers | a build host programs a board without copying the file |

## 9. Open questions for the review

1. Is one ssh-based agent per host acceptable, or must a board host run nothing that this repository ships?
2. Which network links are realistic: a LAN (section 2 allows nearly everything), or a VPN (tools run next to the board only)?
3. How many boards per host, and can they share a cable type (the udev rules and the by-id names have to tell them apart)?
4. Is `openFPGALoader` allowed as the uniform programmer (fewer installs, less vendor tooling), or must the vendor tool load the bitstream?
5. Power: should `boardctl` also switch power (a relay or a smart plug) to recover a board that hangs, as today the only recovery is to reload the bitstream?

## 10. Summary

| Question | Answer |
|----------|--------|
| What | board hosts with one thin agent (`boardctl`) over ssh; builds stay on the build host; the bridge and the stop-and-wait tools run next to the board |
| Why not tunnel the serial port | the protocols are stop-and-wait, a frame is 0.35 ms now: a VPN makes a 10 MB volume take an hour |
| Programmers | copy the file and run the vendor programmer (`quartus_pgm`, `vivado -mode batch`, `openFPGALoader`) on the board host; `hw_server` / `jtagd` / XVC only as a later option *(to verify)* |
| `cpu11_mux.py` | a URL port (one line), `--serve` with a control port, `attach` for local PTYs, the tape push, reconnect |
| Rules | the agent logs and enforces; "program only on request" stays the controller's rule |
| Not done | everything; the items marked *(to verify)* need a host with the hardware |
