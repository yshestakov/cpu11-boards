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
    'vm1': (1, 'cpu_vm1: true, image_vm1: true', {'BTN_HIGH': 0, 'CPU_REGS': 1}),
    'vm2': (2, 'cpu_vm2: true, image_vm2: true', {'BTN_HIGH': 0}),
    'lsi': (4, 'cpu_lsi: true, image_lsi: true', {'BTN_HIGH': 0}),
    't11': (5, 'cpu_t11: true, image_t11: true', {'BTN_HIGH': 0, 'CPU_REGS': 2, 'ACK_UNMAPPED': 1, 'START': 5}),
    'f11': (6, 'cpu_f11: true, image_f11: true', {'BTN_HIGH': 0, 'GPIO_ADDR': 4194252, 'GPIO_AMASK': 4194300, 'GPIO_SEL': 0}),
    'am4': (7, 'cpu_am4: true, image_am4: true', {'BTN_HIGH': 0}),
    'vm3': (3, 'cpu_vm3: true, image_vm3: true', {'BTN_HIGH': 0, 'GPIO_ADDR': 4194252, 'GPIO_AMASK': 4194300, 'GPIO_SEL': 1}),
}
DBGIMG = {'vm2': 'image_dbg_demo_vm2'}

# the targets: (cpu, debug module, clocks in MHz)
TARGETS = [
    ('vm2', False, [18, 22.5, 27, 30, 31.5, 36, 40.5, 45, 49.5, 54]),
]

# the PSRAM bring-up targets (no CPU, nano9k_psram_test.v): clocks in MHz; CK of the memory is clk + 90 degrees (PSDA 0100), the datasheet allows up to 83 MHz with the
# latency of 3 clocks that wb_psram sets
PSRAM_TESTS = [(31.5, '"0100"', '', {}), (36, '"0100"', '', {})]   # (MHz, PSDA, name suffix, extra macros of nano9k_psram_test.v)
# 40.5 MHz: the read pairing is the other one (PAIR 0), the CK phase 135 degrees (the sweep below); with the ID0 gate, and the neighbours of the phase without the gate
PSRAM_TESTS.append((40.5, '"0110"', '', {'PS_PAIR': 0}))
for _psda in ('0101', '0111', '1000'):
    PSRAM_TESTS.append((40.5, '"%s"' % _psda, '_n_p%s_a0_o7' % _psda, {'PS_PAIR': 0, 'PS_NOGATE': 1}))
# the sweep of the read capture at 40.5 MHz (docs/psram.md): PAIR 0/1 x RD_OFF 6/7/8 x PSDA, the ID0 gate of the host test off (NOGATE: the array is judged alone)
for _psda in ('0100', '0110'):
    for _pair in (0, 1):
        for _off in (6, 7, 8):
            PSRAM_TESTS.append((40.5, '"%s"' % _psda, '_n_p%s_a%d_o%d' % (_psda, _pair, _off), {'PS_PAIR': _pair, 'PS_RDOFF': _off, 'PS_NOGATE': 1}))
PSRAM_TESTS += [(45, '"0110"', '', {'PS_PAIR': 0}), (49.5, '"0110"', '', {'PS_PAIR': 0})]
# 45 and 49.5 MHz: the sweep of the read capture (PAIR 0/1 x PSDA, RD_OFF 7), the ID0 gate off
for _f in (45, 49.5):
    for _psda in ('0100', '0110', '1000', '1010'):
        for _pair in (0, 1):
            PSRAM_TESTS.append((_f, '"%s"' % _psda, '_n_p%s_a%d_o7' % (_psda, _pair), {'PS_PAIR': _pair, 'PS_NOGATE': 1}))
PSDA = '"0100"'
# per clock: (PSDA, extra macros) where the 31.5 MHz capture does not work (psram_test sweep, docs/psram.md)
PSRAM_HIGH = {f: ('"0110"', {'PS_PAIR': 0}) for f in (40.5, 45, 49.5)}

# the CPUs with the RAM in the PSRAM (wb_psram, define NANO9K_PSRAM): (target, cpu, image flag, MEM_AW, IMG_WORDS, description, MHz)
PSRAM_SOC = [
    ('vm2_psram_mem_22_5', 'vm2', 'image_vm2_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 22.5),
    ('vm2_psram_22_5',     'vm2', 'image_vm2',         15, 8192, 'the test program (PI)', 22.5),
    ('vm2_psram_mem_27',   'vm2', 'image_vm2_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 27),
    ('vm2_psram_27',       'vm2', 'image_vm2',         15, 8192, 'the test program (PI)', 27),
    ('vm2_psram_mem_31_5', 'vm2', 'image_vm2_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 31.5),
    ('vm2_psram_31_5',     'vm2', 'image_vm2',         15, 8192, 'the test program (PI)', 31.5),
    ('vm1_psram_22_5',     'vm1', 'image_vm1',         15, 8192, 'the test program (PI)', 22.5),
    ('vm1_psram_27',       'vm1', 'image_vm1',         15, 8192, 'the test program (PI)', 27),
    ('vm1_psram_mem_22_5', 'vm1', 'image_vm1_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 22.5),
    ('vm1_psram_31_5',     'vm1', 'image_vm1',         15, 8192, 'the test program (PI)', 31.5),
    ('vm1_psram_36',       'vm1', 'image_vm1',         15, 8192, 'the test program (PI)', 36),
    ('vm1_psram_40_5',     'vm1', 'image_vm1',         15, 8192, 'the test program (PI)', 40.5),
    ('vm1_psram_bench_22_5', 'vm1', 'image_vm1_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 22.5),
    ('vm1_psram_bench_31_5', 'vm1', 'image_vm1_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 31.5),
    ('vm1_psram_bench_36',   'vm1', 'image_vm1_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 36),
    ('vm2_psram_bench_22_5', 'vm2', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 22.5),
    ('vm2_psram_bench_31_5', 'vm2', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 31.5),
    ('vm3_psram_bench_22_5', 'vm3', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 22.5),
    ('vm3_psram_bench_31_5', 'vm3', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 31.5),
    ('lsi_psram_bench_22_5', 'lsi', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 22.5),
    ('lsi_psram_bench_31_5', 'lsi', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 31.5),
    ('am4_psram_bench_22_5', 'am4', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 22.5),
    ('am4_psram_bench_31_5', 'am4', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 31.5),
    ('f11_psram_bench_22_5', 'f11', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 22.5),
    ('f11_psram_bench_31_5', 'f11', 'image_vm2_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 31.5),
    ('t11_psram_bench_22_5', 't11', 'image_vm1_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 22.5),
    ('t11_psram_bench_31_5', 't11', 'image_vm1_psrambench', 15, 8192, 'the speed of the RAM measured with wb_timer (tst/vm1_psrambench.s)', 31.5),
    ('lsi_psram_22_5', 'lsi', 'image_lsi', 15, 8192, 'the test program (PI)', 22.5),
    ('lsi_psram_31_5', 'lsi', 'image_lsi', 15, 8192, 'the test program (PI)', 31.5),
    ('am4_psram_22_5', 'am4', 'image_am4', 15, 8192, 'the test program (PI)', 22.5),
    ('am4_psram_31_5', 'am4', 'image_am4', 15, 8192, 'the test program (PI)', 31.5),
    ('f11_psram_22_5', 'f11', 'image_f11', 20, 8192, 'the test program (PI), a 2 MB RAM window', 22.5),
    ('f11_psram_31_5', 'f11', 'image_f11', 20, 8192, 'the test program (PI), a 2 MB RAM window', 31.5),
    ('t11_psram_22_5', 't11', 'image_t11', 15, 8192, 'the test program', 22.5),
    ('t11_psram_31_5', 't11', 'image_t11', 15, 8192, 'the test program', 31.5),
    ('vm3_psram_22_5', 'vm3', 'image_vm3', 20, 8192, 'the test program (PI), a 2 MB RAM window', 22.5),
    ('vm3_psram_31_5', 'vm3', 'image_vm3', 20, 8192, 'the test program (PI), a 2 MB RAM window', 31.5),
    ('vm3_psram_mem_31_5', 'vm3', 'image_vm2_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 31.5),
    ('lsi_psram_mem_31_5', 'lsi', 'image_vm2_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 31.5),
    ('am4_psram_mem_31_5', 'am4', 'image_vm2_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 31.5),
    ('f11_psram_mem_31_5', 'f11', 'image_vm2_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 31.5),
    ('t11_psram_mem_31_5', 't11', 'image_vm1_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 31.5),
    ('vm1_psram_dbg_31_5', 'vm1', 'image_dbg_demo_vm1', 15, 8192, 'the debug module wb_dbg on channel 4 and its demo program (fit check)', 31.5),
    ('vm2_psram_dbg_31_5', 'vm2', 'image_dbg_demo_vm2', 15, 8192, 'the debug module wb_dbg on channel 4 and its demo program (fit check)', 31.5),
    ('vm3_psram_dbg_31_5', 'vm3', 'image_dbg_demo_vm3', 15, 8192, 'the debug module wb_dbg on channel 4 and its demo program (fit check)', 31.5),
    ('lsi_psram_dbg_31_5', 'lsi', 'image_dbg_demo_vm3', 15, 8192, 'the debug module wb_dbg on channel 4 and its demo program (fit check)', 31.5),
    ('am4_psram_dbg_31_5', 'am4', 'image_dbg_demo_vm3', 15, 8192, 'the debug module wb_dbg on channel 4 and its demo program (fit check)', 31.5),
    ('f11_psram_dbg_31_5', 'f11', 'image_dbg_demo_vm3', 15, 8192, 'the debug module wb_dbg on channel 4 and its demo program (fit check)', 31.5),
    ('t11_psram_dbg_31_5', 't11', 'image_dbg_demo_t11', 15, 8192, 'the debug module wb_dbg on channel 4 and its demo program (fit check)', 31.5),
    ('lsi_psram_36', 'lsi', 'image_lsi', 15, 8192, 'the test program (PI)', 36),
    ('lsi_psram_40_5', 'lsi', 'image_lsi', 15, 8192, 'the test program (PI)', 40.5),
    ('lsi_psram_45', 'lsi', 'image_lsi', 15, 8192, 'the test program (PI)', 45),
    ('lsi_psram_49_5', 'lsi', 'image_lsi', 15, 8192, 'the test program (PI)', 49.5),
    ('am4_psram_36', 'am4', 'image_am4', 15, 8192, 'the test program (PI)', 36),
    ('am4_psram_40_5', 'am4', 'image_am4', 15, 8192, 'the test program (PI)', 40.5),
    ('am4_psram_45', 'am4', 'image_am4', 15, 8192, 'the test program (PI)', 45),
    ('am4_psram_49_5', 'am4', 'image_am4', 15, 8192, 'the test program (PI)', 49.5),
    ('f11_psram_36', 'f11', 'image_f11', 20, 8192, 'the test program (PI), a 2 MB RAM window', 36),
    ('f11_psram_40_5', 'f11', 'image_f11', 20, 8192, 'the test program (PI), a 2 MB RAM window', 40.5),
    ('f11_psram_45', 'f11', 'image_f11', 20, 8192, 'the test program (PI), a 2 MB RAM window', 45),
    ('f11_psram_49_5', 'f11', 'image_f11', 20, 8192, 'the test program (PI), a 2 MB RAM window', 49.5),

    # the SD card (wb_sdio, the microSD slot) with the program sdtest from the PSRAM image (tst/sdnano.s)
    ('vm1_psram_sd_22_5', 'vm1', 'image_sdnano_jmp', 15, 1024, 'the SD card test (sdtest, wb_sdio at 17777400)', 22.5),
    ('vm2_psram_sd_22_5', 'vm2', 'image_sdnano_vec', 15, 1024, 'the SD card test (sdtest, wb_sdio at 17777400)', 22.5),
    ('vm3_psram_sd_22_5', 'vm3', 'image_sdnano_vec', 15, 1024, 'the SD card test (sdtest, wb_sdio at 17777400)', 22.5),
    ('lsi_psram_sd_22_5', 'lsi', 'image_sdnano_vec', 15, 1024, 'the SD card test (sdtest, wb_sdio at 17777400)', 22.5),
    ('am4_psram_sd_22_5', 'am4', 'image_sdnano_vec', 15, 1024, 'the SD card test (sdtest, wb_sdio at 17777400)', 22.5),
    ('f11_psram_sd_22_5', 'f11', 'image_sdnano_vec', 15, 1024, 'the SD card test (sdtest, wb_sdio at 17777400)', 22.5),
    ('t11_psram_sd_22_5', 't11', 'image_sdnano_jmp', 15, 1024, 'the SD card test (sdtest, wb_sdio at 17777400)', 22.5),    ('vm1_psram_mem_31_5', 'vm1', 'image_vm1_memtest', 15, 8192, 'the memory test (a pattern over 8 KB .. 56 KB)', 31.5),

    # the speed of the card (sdrawspeed through wb_timer), the SD clock is the system clock / (4 x divider)
    ('vm2_psram_sd_speed_22_5', 'vm2', 'image_sdspeed_vec', 15, 1280, 'the raw read speed of the SD card (sdrawspeed, wb_timer)', 22.5),
    ('lsi_psram_sd_speed_22_5', 'lsi', 'image_sdspeed_vec', 15, 1280, 'the raw read speed of the SD card (sdrawspeed, wb_timer)', 22.5),
    ('lsi_psram_sd_speed_49_5', 'lsi', 'image_sdspeed_vec', 15, 1280, 'the raw read speed of the SD card (sdrawspeed, wb_timer)', 49.5),
    # the FAT12 volume of the card: the root directory (sdls) and the speed of reading a file (sdspeed, wb_timer)
    ('vm2_psram_sd_ls_22_5', 'vm2', 'image_sdls_vec', 15, 2048, 'the root directory of the first partition of the SD card (sdls)', 22.5),
    ('vm2_psram_sd_fspeed_22_5', 'vm2', 'image_sdfspeed_vec', 15, 2048, 'the read speed of a file of the SD card (sdspeed, wb_timer)', 22.5),
    ('lsi_psram_sd_ls_49_5', 'lsi', 'image_sdls_vec', 15, 2048, 'the root directory of the first partition of the SD card (sdls)', 49.5),
    ('lsi_psram_sd_fspeed_49_5', 'lsi', 'image_sdfspeed_vec', 15, 2048, 'the read speed of a file of the SD card (sdspeed, wb_timer)', 49.5),
    # the interrupt of the SD controller (vector 0200, BR5): sdirq
    ('vm2_psram_sd_irq_22_5', 'vm2', 'image_sdirq_vec', 15, 1280, 'the interrupt of the SD controller, vector 0200 BR5 (sdirq)', 22.5),
    ('vm3_psram_sd_irq_22_5', 'vm3', 'image_sdirq_vec', 15, 1280, 'the interrupt of the SD controller, vector 0200 BR5 (sdirq)', 22.5),
    ('lsi_psram_sd_irq_49_5', 'lsi', 'image_sdirq_vec', 15, 1280, 'the interrupt of the SD controller, vector 0200 BR5 (sdirq)', 49.5),
    ('vm1_psram_sd_irq_22_5', 'vm1', 'image_sdirq_jmp', 15, 1280, 'the interrupt of the SD controller, vector 0200 BR5 (sdirq)', 22.5),
    ('t11_psram_sd_irq_22_5', 't11', 'image_sdirq_jmp', 15, 1280, 'the interrupt of the SD controller, vector 0200 BR5 (sdirq)', 22.5),
    ('am4_psram_sd_irq_22_5', 'am4', 'image_sdirq_vec', 15, 1280, 'the interrupt of the SD controller, vector 0200 BR5 (sdirq)', 22.5),
    ('f11_psram_sd_irq_22_5', 'f11', 'image_sdirq_vec', 15, 1280, 'the interrupt of the SD controller, vector 0200 BR5 (sdirq)', 22.5),
    # the boot ROM (absolute loader at 0173000) instead of an image: the .lda tapes of lib/soc/tst/*_nano.lda are loaded over the link, the SD slot and wb_timer are there
    ('vm1_psram_sd_rom_22_5', 'vm1', 'image_none', 15, 0, 'the boot ROM and the paper tape reader, the program is an .lda tape (the SD card tests)', 22.5),
    ('vm2_psram_sd_rom_22_5', 'vm2', 'image_none', 15, 0, 'the boot ROM and the paper tape reader, the program is an .lda tape (the SD card tests)', 22.5),
    ('vm3_psram_sd_rom_22_5', 'vm3', 'image_none', 15, 0, 'the boot ROM and the paper tape reader, the program is an .lda tape (the SD card tests)', 22.5),
    ('lsi_psram_sd_rom_22_5', 'lsi', 'image_none', 15, 0, 'the boot ROM and the paper tape reader, the program is an .lda tape (the SD card tests)', 22.5),
    ('am4_psram_sd_rom_22_5', 'am4', 'image_none', 15, 0, 'the boot ROM and the paper tape reader, the program is an .lda tape (the SD card tests)', 22.5),
    ('f11_psram_sd_rom_22_5', 'f11', 'image_none', 15, 0, 'the boot ROM and the paper tape reader, the program is an .lda tape (the SD card tests)', 22.5),
    ('t11_psram_sd_rom_22_5', 't11', 'image_none', 15, 0, 'the boot ROM and the paper tape reader, the program is an .lda tape (the SD card tests)', 22.5),]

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
    regions = {'ladder': ['', ''], 'psram': ['', ''], 'psram_soc': ['', '']}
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
    for f, psda, suf, xm in PSRAM_TESTS:
        i, fb = RATIO[f]
        clk = int(round(f * 1e6))
        div = clk // 921600
        lb = clk // div
        n = name(f) + suf
        lines = ["// Macros of the target psram_test_%s: 27 MHz * %d / %d = %g MHz, VCO %g MHz, CK of the PSRAM PSDA %s (x 22.5 degrees) after the clock, link divisor %d" % (n, fb, i, f, f * odiv(f), psda, div),
                 "`define NANO9K_SYS_CLOCK %d" % clk, "`define NANO9K_LINK_BAUD %d" % lb,
                 "`define NANO9K_PLL_IDIV %d" % (i - 1), "`define NANO9K_PLL_FBDIV %d" % (fb - 1), "`define NANO9K_PLL_ODIV %d" % odiv(f), "`define NANO9K_PLL_PSDA %s" % psda] + ["`define NANO9K_%s %s" % kv for kv in xm.items()]
        files['syn/nano9k_psram_test_%s.v' % n] = '\n'.join(lines) + '\n'
        regions['psram'][0] += "  defs_psram_test_%s:\n    files:\n      - syn/nano9k_psram_test_%s.v: {file_type: verilogSource}\n\n" % (n, n)
        regions['psram'][1] += ("  psram_test_%s:\n    <<: *default\n    description: PSRAM bring-up at %g MHz (%s), host memory test over the USB UART (tools/ddr3_test.py --id PS --clock %g --mem-bytes 0x400000)\n"
                                "    filesets: [defs_psram_test_%s, rtl_psram, constraints]\n    toplevel: nano9k_psram\n\n" % (n, f, psda, f, n))
    for tname, cpu, img, maw, words, what, f in PSRAM_SOC:
        cid, flags, extra = CPU[cpu]
        i, fb = RATIO[f]
        clk = int(round(f * 1e6))
        div = clk // 921600
        lb = clk // div
        lines = ["// Macros of the target %s: the %s at %g MHz (27 MHz * %d / %d, VCO %g MHz) with the RAM in the embedded PSRAM behind wb_psram (lib/wb_psram), CK 90 degrees after the clock," % (tname, cpu, f, fb, i, f * odiv(f)),
                 "// link divisor %d. RAM window 2**%d words, %d words of the image are copied into the PSRAM: %s." % (div, maw, words, what),
                 "`define NANO9K_PSRAM 1", "`define NANO9K_SYS_CLOCK %d" % clk, "`define NANO9K_LINK_BAUD %d" % lb, "`define NANO9K_CPU_ID %d" % cid,
                 "`define NANO9K_PLL_IDIV %d" % (i - 1), "`define NANO9K_PLL_FBDIV %d" % (fb - 1), "`define NANO9K_PLL_ODIV %d" % odiv(f), "`define NANO9K_PLL_PSDA %s" % PSRAM_HIGH.get(f, (PSDA, {}))[0],
                 "`define NANO9K_MEM_AW %d" % maw, "`define NANO9K_IMG_WORDS %d" % words]
        extra = dict(extra, **PSRAM_HIGH.get(f, (PSDA, {}))[1])
        if '_dbg_' in tname:
            extra = dict(extra, DEBUG=1)
        if img.endswith('psrambench') or 'sdspeed' in img or 'sdfspeed' in img:
            extra = dict(extra, TIMER=1)
        if '_rom_' in tname:   # the boot ROM and the reader on channel 1: the PSRAM is empty (no image), the program is an .lda tape served by cpu11_mux.py --lda (docs/bootrom.md, docs/sdcard.md)
            extra = dict(extra, BOOT_ROM=1, TIMER=1)
        sd = '_psram_sd_' in tname
        if sd:
            extra = dict(extra, SDIO=1)
        lines += ["`define NANO9K_%s %s" % (k, v) for k, v in extra.items()]
        files['syn/nano9k_%s.v' % tname] = '\n'.join(lines) + '\n'
        regions['psram_soc'][0] += "  defs_%s:\n    files:\n      - syn/nano9k_%s.v: {file_type: verilogSource}\n\n" % (tname, tname)
        regions['psram_soc'][1] += ("  %s:\n    <<: *default\n    description: %s SoC at %g MHz with the RAM in the embedded PSRAM, %s\n"
                                    "    filesets: [defs_%s, %srtl, psram_soc, constraints]\n    flags: {%s: true, %s: true}\n\n" % (tname, cpu.upper(), f, what, tname, 'sdio, ' if sd else '', 'cpu_' + cpu, img))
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
