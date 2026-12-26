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


# the targets with the RAM in the SDRAM (macro NANO20K_SDRAM, docs/mem_ctrl.md): the SoC on the memory clock (27 MHz), the controller at 54 MHz.
# (target name, cpu, image flag, MEM_AW (RAM window, words), IMG_WORDS (words of test.mem copied into the SDRAM), description of the program)
SDRAM = [
    ('vm2_sdram_27',        'vm2', 'image_vm2',          15, 8192,  'the test program (PI)'),
    ('vm2_sdram_mem_27',    'vm2', 'image_vm2_memtest',  15, 8192,  'the memory test (a pattern over 8 KB .. 56 KB)'),
    ('vm3_sdram_27',        'vm3', 'image_vm3',          20, 8192,  'the test program (PI), a 2 MB RAM window'),
    ('vm3_sdram_mmu_27',    'vm3', 'image_vm3_mmutest',  20, 16384, 'the 22-bit MMU memory test over 64 KB .. 2 MB'),
    ('f11_sdram_27',        'f11', 'image_f11',          20, 8192,  'the test program (PI), a 2 MB RAM window'),
    ('f11_sdram_mmu_27',    'f11', 'image_vm3_mmutest',  20, 16384, 'the 22-bit MMU memory test over 64 KB .. 2 MB'),
    ('vm1_sdram_27',        'vm1', 'image_vm1',          15, 8192,  'the test program (PI)'),
    ('lsi_sdram_27',        'lsi', 'image_lsi',          15, 8192,  'the test program (PI)'),
    ('am4_sdram_27',        'am4', 'image_am4',          15, 8192,  'the test program (PI)'),
    ('t11_sdram_27',        't11', 'image_t11',          15, 8192,  'the test program'),
]


# the same with the Gowin SDRAM controller IP and wb_sdram_gw (macro NANO20K_SDRC_GW): (target name, cpu, image flag, MEM_AW, IMG_WORDS, description, controller MHz, the SoC on half of it)
GWSDRAM = [
    ('vm2_gwsdram_27',      'vm2', 'image_vm2',          15, 8192,  'the test program (PI)', 54, True),
    ('vm2_gwsdram_mem_27',  'vm2', 'image_vm2_memtest',  15, 8192,  'the memory test (a pattern over 8 KB .. 56 KB)', 54, True),
    ('vm2_gwsdram_54',      'vm2', 'image_vm2',          15, 8192,  'the test program (PI)', 54, False),
    ('vm2_gwsdram_mem_54',  'vm2', 'image_vm2_memtest',  15, 8192,  'the memory test (a pattern over 8 KB .. 56 KB)', 54, False),
    ('vm2_gwsdram_mem_108', 'vm2', 'image_vm2_memtest',  15, 8192,  'the memory test (a pattern over 8 KB .. 56 KB), the controller at 108 MHz', 108, True),
    ('vm2_gwsdram_108',     'vm2', 'image_vm2',          15, 8192,  'the test program (PI), the controller at 108 MHz', 108, True),
    ('vm3_gwsdram_108', 'vm3', 'image_vm3', 20, 8192,  'the test program (PI), a 2 MB RAM window, the controller at 108 MHz', 108, True),
    ('f11_gwsdram_108', 'f11', 'image_f11', 20, 8192,  'the test program (PI), a 2 MB RAM window, the controller at 108 MHz', 108, True),
    ('vm1_gwsdram_108', 'vm1', 'image_vm1', 15, 8192,  'the test program (PI), the controller at 108 MHz', 108, True),
    ('lsi_gwsdram_108', 'lsi', 'image_lsi', 15, 8192,  'the test program (PI), the controller at 108 MHz', 108, True),
    ('am4_gwsdram_108', 'am4', 'image_am4', 15, 8192,  'the test program (PI), the controller at 108 MHz', 108, True),
    ('t11_gwsdram_108', 't11', 'image_t11', 15, 8192,  'the test program, the controller at 108 MHz', 108, True),
    ('vm3_gwsdram_mmu_108', 'vm3', 'image_vm3_mmutest',  20, 16384, 'the 22-bit MMU memory test over 64 KB .. 2 MB, the controller at 108 MHz', 108, True),
    ('f11_gwsdram_mmu_108', 'f11', 'image_vm3_mmutest',  20, 16384, 'the 22-bit MMU memory test over 64 KB .. 2 MB, the controller at 108 MHz', 108, True),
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
    # the targets with the RAM in the SDRAM
    sd = regions['sdram'] = ['', '']
    for tname, cpu, img, maw, words, what in SDRAM:
        cid, flags, extra = CPU[cpu]
        extra = dict(extra)
        extra['MEM_AW'] = maw
        lines = ["// Macros of the target %s: the %s with the RAM in the SDRAM (docs/mem_ctrl.md), the SoC on the memory clock: the controller (wb_clk) runs at 54 MHz, the memory clock and the SoC at" % (tname, cpu),
                 "// 27 MHz, link divisor 29 (931034 baud). RAM window 2**%d words, %d words of the image are copied into the SDRAM: %s." % (maw, words, what),
                 "`define NANO20K_SDRAM 1", "`define NANO20K_SOC_HALF 1", "`define NANO20K_SYS_CLOCK 27000000", "`define NANO20K_LINK_BAUD 930000",
                 "`define NANO20K_CPU_ID %d" % cid, "`define NANO20K_PLL_IDIV 0", "`define NANO20K_PLL_FBDIV 1", "`define NANO20K_PLL_ODIV 16",
                 "`define NANO20K_IMG_WORDS %d" % words]
        lines += ["`define NANO20K_%s %s" % (k, v) for k, v in extra.items()]
        dn = 'defs_' + tname
        files['syn/nano20k_%s.v' % tname] = '\n'.join(lines) + '\n'
        sd[0] += "  %s:\n    files:\n      - syn/nano20k_%s.v: {file_type: verilogSource}\n\n" % (dn, tname)
        sd[1] += ("  %s:\n    <<: *default\n    description: %s SoC at 27 MHz (the memory clock) with the RAM in the embedded SDRAM, %s\n"
                  "    filesets: [%s, rtl, sdram_soc, constraints]\n    flags: {%s: true, %s: true}\n\n" % (tname, cpu.upper(), what, dn, 'cpu_' + cpu, img))
    # the Gowin controller
    gw = regions['gwsdram'] = ['', '']
    for tname, cpu, img, maw, words, what, cmhz, half in GWSDRAM:
        cid, flags, extra = CPU[cpu]
        extra = dict(extra)
        extra['MEM_AW'] = maw
        i, fb = RATIO[cmhz]
        soc = int(round(cmhz * 1e6)) // (2 if half else 1)
        div = soc // 921600
        lb = soc // div
        lines = ["// Macros of the target %s: the %s with the RAM in the embedded SDRAM behind the Gowin SDRAM controller IP and the cache of wb_sdram_gw (docs/mem_ctrl.md)," % (tname, cpu),
                 "// the controller at %g MHz, the SoC at %g MHz, link divisor %d. RAM window 2**%d words, %d words of the image are copied into the SDRAM: %s." % (cmhz, soc / 1e6, div, maw, words, what),
                 "`define NANO20K_SDRAM 1", "`define NANO20K_SDRC_GW 1"]
        if half:
            lines.append("`define NANO20K_SOC_HALF 1")
        lines += ["`define NANO20K_SYS_CLOCK %d" % soc, "`define NANO20K_LINK_BAUD %d" % lb, "`define NANO20K_CPU_ID %d" % cid,
                  "`define NANO20K_PLL_IDIV %d" % (i - 1), "`define NANO20K_PLL_FBDIV %d" % (fb - 1), "`define NANO20K_PLL_ODIV %d" % odiv(cmhz),
                  "`define NANO20K_IMG_WORDS %d" % words,
                  # the phase of the chip clock (CLKOUTP, steps of 22.5 degrees): about 3.5 ns ahead of the controller clock; measured at 54 MHz with the host suite: 247.5 .. 337.5 degrees work at 54 MHz, 180 .. 337.5 at 108 MHz
                  "`define NANO20K_PLL_PSDA \"%s\"" % ("1101" if cmhz <= 54 else "1100")]
        lines += ["`define NANO20K_%s %s" % (k, v) for k, v in extra.items()]
        dn = 'defs_' + tname
        files['syn/nano20k_%s.v' % tname] = '\n'.join(lines) + '\n'
        gw[0] += "  %s:\n    files:\n      - syn/nano20k_%s.v: {file_type: verilogSource}\n\n" % (dn, tname)
        gw[1] += ("  %s:\n    <<: *default\n    description: %s SoC at %g MHz with the RAM in the embedded SDRAM, Gowin controller IP at %g MHz and the cache, %s\n"
                  "    filesets: [%s, rtl, sdram_gw_soc, constraints]\n    flags: {%s: true, %s: true, sdrc_model: false}\n\n" % (tname, cpu.upper(), soc / 1e6, cmhz, what, dn, 'cpu_' + cpu, img))
    return files, regions


def main():
    check = '--check' in sys.argv[1:]
    files, regions = generate()
    changed = []
    for path, text in sorted(files.items()):
        text = '// SPDX-License-Identifier: MIT\n' + text if path.endswith('.v') else text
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
