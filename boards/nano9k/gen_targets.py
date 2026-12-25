#!/usr/bin/env python3
"""Generate the clock targets of boards/nano9k: the macro files syn/nano9k_<cpu>[_dbg]_<MHz>.v, and the filesets and targets between the
markers "# ladder ... begin/end" of nano9k.core (one region for every target of TARGETS).

    boards/nano9k/gen_targets.py            # write the files for the lists TARGETS below
    boards/nano9k/gen_targets.py --check    # only compare, exit 1 if a file or the core would change

The system clock comes from the rPLL: f = 27 MHz * FBDIV / IDIV (PFD = 27 / IDIV >= 3 MHz, so IDIV <= 9), the VCO is f * ODIV and must be
400..1200 MHz on the GW1NR-9 C6/I5 (DS117 table 3-21; docs/board-nano9k.md). The link divisor is floor(f / 921600): the FPGA must not be slower
than the host. Add a clock: put its ratio in RATIO, its MHz in the list of the CPU, run the script, then build it with gw_fusesoc.sh.
Only the vm2 is generated so far (the first step of the port: the RAM is the BSRAM, 26 blocks of 18 Kbit); the other CPUs are copied from
boards/nano20k/gen_targets.py when they are tried.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__)) + '/'

# MHz: (IDIV, FBDIV)
RATIO = {18: (3, 2), 30: (9, 10), 22.5: (6, 5), 27: (1, 1), 31.5: (6, 7), 36: (3, 4), 40.5: (2, 3), 45: (3, 5), 49.5: (6, 11), 54: (1, 2), 58.5: (6, 13), 60.75: (4, 9), 63: (3, 7)}

# per CPU: panel CPU ID, flags of the plain target, extra macros of the top
CPU = {
    'vm2': (2, 'cpu_vm2: true, image_vm2: true', {'BTN_HIGH': 0}),
}
DBGIMG = {'vm2': 'image_dbg_demo_vm2'}

# the targets: (cpu, debug module, clocks in MHz)
TARGETS = [
    ('vm2', False, [18, 22.5, 27, 30, 31.5, 36, 40.5, 45, 49.5, 54]),
]


def name(f):
    return ('%g' % f).replace('.', '_')


def odiv(f):
    for o in (128, 112, 96, 80, 64, 48, 32, 16, 8, 4, 2):
        if 400 <= f * o <= 1200:
            return o
    raise SystemExit('no ODIV for %s MHz' % f)


def generate():
    """-> (files {path: text}, {region: (filesets text, targets text)})"""
    files = {}
    regions = {'ladder': ['', '']}
    for cpu, dbg, freqs in TARGETS:
        cid, flags, extra = CPU[cpu]
        extra = dict(extra)
        if dbg:
            flags = re.sub(r'image_\w+', DBGIMG[cpu], flags)
            extra['DEBUG'] = 1
        tag = cpu + ('_mux_dbg' if dbg else '_mux')
        dn = cpu + ('_dbg' if dbg else '')
        region = regions['ladder']
        for f in freqs:
            i, fb = RATIO[f]
            assert abs(27.0 * fb / i - f) < 1e-9 and i <= 9, f
            clk = int(round(f * 1e6))
            div = clk // 921600
            lb = clk // div
            assert clk // lb == div, (f, div, lb)
            n = name(f)
            lines = ["// Macros of the target %s_%s: 27 MHz * %d / %d = %g MHz, VCO %g MHz, link divisor %d (%.0f baud, %+.2f %% from 921600)" %
                     (tag, n, fb, i, f, f * odiv(f), div, clk / div, (clk / div / 921600 - 1) * 100),
                     "`define NANO9K_SYS_CLOCK %d" % clk, "`define NANO9K_LINK_BAUD %d" % lb, "`define NANO9K_CPU_ID %d" % cid,
                     "`define NANO9K_PLL_IDIV %d" % (i - 1), "`define NANO9K_PLL_FBDIV %d" % (fb - 1), "`define NANO9K_PLL_ODIV %d" % odiv(f)]
            lines += ["`define NANO9K_%s %s" % (k, v) for k, v in extra.items()]
            files['syn/nano9k_%s_%s.v' % (dn, n)] = '\n'.join(lines) + '\n'
            region[0] += "  defs_%s_%s:\n    files:\n      - syn/nano9k_%s_%s.v: {file_type: verilogSource}\n\n" % (dn, n, dn, n)
            region[1] += ("  %s_%s:\n    <<: *default\n    description: %s SoC at %g MHz%s, console and panel over the USB UART\n"
                          "    filesets: [defs_%s_%s, rtl, constraints]\n    flags: {%s}\n\n" %
                          (tag, n, cpu.upper(), f, " with the debug module on channel 4" if dbg else "", dn, n, flags))
    return files, regions


def main():
    check = '--check' in sys.argv[1:]
    files, regions = generate()
    changed = []
    for path, text in sorted(files.items()):
        old = open(HERE + path).read() if os.path.exists(HERE + path) else None
        if old != text:
            changed.append(path)
            if not check:
                open(HERE + path, 'w').write(text)
    core = open(HERE + 'nano9k.core').read()
    new = core
    for region, (fs, tg) in regions.items():
        for kind, text in (('filesets', fs), ('targets', tg)):
            pat = re.compile(r'(  # %s %s begin\n).*?(  # %s %s end\n)' % (region, kind, region, kind), re.S)
            if not pat.search(new):
                raise SystemExit('marker "# %s %s begin/end" not found in nano9k.core' % (region, kind))
            new = pat.sub(lambda m: m.group(1) + text + m.group(2), new, count=1)
    if new != core:
        changed.append('nano9k.core')
        if not check:
            open(HERE + 'nano9k.core', 'w').write(new)
    for c in changed:
        print(('would change ' if check else 'wrote ') + c)
    print('%d files, %s' % (len(files), 'differences' if changed else 'no changes'))
    return 1 if (check and changed) else 0


if __name__ == '__main__':
    sys.exit(main())
