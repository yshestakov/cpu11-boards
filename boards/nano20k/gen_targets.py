#!/usr/bin/env python3
"""Generate the clock targets of boards/nano20k: the macro files syn/nano20k_<cpu>[_dbg]_<MHz>.v, the filesets and the targets between the
markers "# ladder ... begin/end" (the vm2 plain ladder) and "# cpus ... begin/end" (the other CPUs, and every CPU with wb_dbg) of nano20k.core.

    boards/nano20k/gen_targets.py            # write the files for the lists TARGETS below
    boards/nano20k/gen_targets.py --check    # only compare, exit 1 if a file or the core would change

The system clock comes from the rPLL: f = 27 MHz * FBDIV / IDIV (PFD = 27 / IDIV >= 3 MHz, so IDIV <= 9), the VCO is f * ODIV and must be 500..1250 MHz
(see docs/board-nano20k.md). The link divisor is floor(f / 921600): the FPGA must not be slower than the host.
Add a clock: put its ratio in RATIO, its MHz in the list of the CPU, run the script, then build it with gw_batch.sh.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__)) + '/'

# MHz: (IDIV, FBDIV)
RATIO = {31.5: (6, 7), 36: (3, 4), 40.5: (2, 3), 45: (3, 5), 49.5: (6, 11), 54: (1, 2), 58.5: (6, 13), 59.4: (5, 11), 60.75: (4, 9), 63: (3, 7),
         67.5: (2, 5), 72: (3, 8), 75.6: (5, 14), 81: (1, 3), 85.5: (6, 19), 90: (3, 10), 94.5: (2, 7), 99: (3, 11), 108: (1, 4)}

# per CPU: panel CPU ID, flags of the plain target, extra macros of the top (the settings of the DE0 targets of the same CPU)
CPU = {
    'vm1': (1, 'cpu_vm1: true, image_vm1: true', {'CPU_REGS': 1}),
    'vm2': (2, 'cpu_vm2: true, image_vm2: true', {}),
    'vm3': (3, 'cpu_vm3: true, image_vm3: true', {'MEM_AW': 14, 'GPIO_ADDR': 4194252, 'GPIO_AMASK': 4194300, 'GPIO_SEL': 1}),
    'lsi': (4, 'cpu_lsi: true, image_lsi: true', {}),
    't11': (5, 'cpu_t11: true, image_t11: true', {'CPU_REGS': 2, 'ACK_UNMAPPED': 1, 'START': 5}),
    'f11': (6, 'cpu_f11: true, image_f11: true', {'MEM_AW': 14, 'GPIO_ADDR': 4194252, 'GPIO_AMASK': 4194300, 'GPIO_SEL': 0}),
    'am4': (7, 'cpu_am4: true, image_am4: true', {}),
}
# the demo image of the debug targets (as on the DE0)
DBGIMG = {'vm1': 'image_dbg_demo_vm1', 'vm2': 'image_dbg_demo_vm2', 'vm3': 'image_dbg_demo_vm3', 'lsi': 'image_dbg_demo_vm3',
          't11': 'image_dbg_demo_t11', 'f11': 'image_dbg_demo_vm3', 'am4': 'image_dbg_demo_vm3'}

# the targets: (cpu, debug module, clocks in MHz); vm2 plain goes to the "ladder" region (vm2_mux_54 of the core is written by hand)
TARGETS = [
    ('vm2', False, [49.5, 58.5, 59.4, 60.75, 63, 67.5, 72, 75.6, 81, 85.5, 90]),
    ('vm1', False, [40.5, 49.5, 54, 63, 67.5, 72, 75.6, 81, 85.5, 90, 94.5, 99]),
    ('vm3', False, [40.5, 49.5, 54, 58.5, 60.75, 63]),
    ('lsi', False, [40.5, 49.5, 54, 58.5, 60.75, 63, 67.5, 72, 75.6, 81]),
    ('t11', False, [40.5, 49.5, 54, 58.5, 60.75, 63, 67.5, 72]),
    ('f11', False, [40.5, 49.5, 54, 60.75, 63, 67.5, 72, 75.6, 81, 85.5]),
    ('am4', False, [40.5, 49.5, 54, 58.5, 60.75, 63, 67.5, 72]),
    ('vm1', True, [49.5, 54, 58.5, 60.75, 63, 67.5, 72]),
    ('vm2', True, [49.5, 54, 58.5, 60.75, 63, 67.5]),
    ('vm3', True, [49.5, 54, 58.5, 60.75]),
    ('lsi', True, [49.5, 54, 58.5, 60.75, 63, 67.5]),
    ('t11', True, [49.5, 54, 58.5, 60.75, 63, 67.5]),
    ('f11', True, [49.5, 54, 58.5, 60.75, 63, 67.5, 72]),
    ('am4', True, [49.5, 54, 58.5, 60.75, 63, 67.5]),
]


def name(f):
    return ('%g' % f).replace('.', '_')


def odiv(f):
    for o in (128, 112, 96, 80, 64, 48, 32, 16, 8, 4, 2):
        if 500 <= f * o <= 1250:
            return o
    raise SystemExit('no ODIV for %s MHz' % f)


def generate():
    """-> (files {path: text}, {region: (filesets text, targets text)})"""
    files = {}
    regions = {'ladder': ['', ''], 'cpus': ['', '']}
    for cpu, dbg, freqs in TARGETS:
        cid, flags, extra = CPU[cpu]
        extra = dict(extra)
        if dbg:
            flags = re.sub(r'image_\w+', DBGIMG[cpu], flags)
            extra['DEBUG'] = 1
        tag = cpu + ('_mux_dbg' if dbg else '_mux')
        dn = cpu + ('_dbg' if dbg else '')
        region = regions['ladder'] if (cpu == 'vm2' and not dbg) else regions['cpus']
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
                     "`define NANO20K_SYS_CLOCK %d" % clk, "`define NANO20K_LINK_BAUD %d" % lb, "`define NANO20K_CPU_ID %d" % cid,
                     "`define NANO20K_PLL_IDIV %d" % (i - 1), "`define NANO20K_PLL_FBDIV %d" % (fb - 1), "`define NANO20K_PLL_ODIV %d" % odiv(f)]
            lines += ["`define NANO20K_%s %s" % (k, v) for k, v in extra.items()]
            files['syn/nano20k_%s_%s.v' % (dn, n)] = '\n'.join(lines) + '\n'
            region[0] += "  defs_%s_%s:\n    files:\n      - syn/nano20k_%s_%s.v: {file_type: verilogSource}\n\n" % (dn, n, dn, n)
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
    core = open(HERE + 'nano20k.core').read()
    new = core
    for region, (fs, tg) in regions.items():
        for kind, text in (('filesets', fs), ('targets', tg)):
            pat = re.compile(r'(  # %s %s begin\n).*?(  # %s %s end\n)' % (region, kind, region, kind), re.S)
            if not pat.search(new):
                raise SystemExit('marker "# %s %s begin/end" not found in nano20k.core' % (region, kind))
            new = pat.sub(lambda m: m.group(1) + text + m.group(2), new, count=1)
    if new != core:
        changed.append('nano20k.core')
        if not check:
            open(HERE + 'nano20k.core', 'w').write(new)
    for c in changed:
        print(('would change ' if check else 'wrote ') + c)
    print('%d files, %d targets, %s' % (len(files), len(files), 'differences' if changed else 'no changes'))
    return 1 if (check and changed) else 0


if __name__ == '__main__':
    sys.exit(main())
