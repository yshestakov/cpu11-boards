#!/usr/bin/env python3
"""Make a Gowin project script (gw_sh) from the EDAM file that FuseSoC writes for a target.

edalize 0.6.8 has a Gowin tool, but it stops with KeyError 'file_type' on include files (wb_common.vh) and has no include path and no
macros. FuseSoC writes the .eda.yml before it creates the tool, so this script reads that file:

    gw_project.py <work_root>/<core>.eda.yml [--part P --version V]  ->  <work_root>/nano20k_project.tcl

Run it from the work root (the files of the EDAM file are relative to it). See gw_fusesoc.sh for the whole flow.
"""
import argparse
import os
import sys

import yaml


# the files of the SDRAM controller IP in the order of the generator (sdrc_defines.v of the IP comes from lib/gowin_sdrc)
IP_FILES = ["SDRAM_controller_top_SIP.v", "sdrc_control_fsm.v", "sdrc_user_interface.v", "sdrc_autorefresh.v", "sdrc_top.v", "top_defines.v"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("edam")
    ap.add_argument("--out", default="nano20k_project.tcl")
    ap.add_argument("--part", default="GW2AR-LV18QN88C8/I7")
    ap.add_argument("--device-version", default="", help="only if this gw_sh knows -device_version (the one on samar does not)")
    ap.add_argument("--device-name", default="GW2AR-18C")
    ap.add_argument("--steps", default="all", help="gw_sh 'run' argument: syn, pnr or all")
    ap.add_argument("--looplimit", type=int, default=65536)
    ap.add_argument("--option", action="append", default=["-use_mode_as_gpio 1", "-place_option 1", "-route_option 2"],
                    help="more set_option arguments (default: the buttons S1/S2 are on the dedicated MODE pins 87/88 of the package: -use_mode_as_gpio 1; place and route algorithms 1 and 2 gave +10 MHz on the vm2)")
    a = ap.parse_args()

    edam = yaml.safe_load(open(a.edam))
    lines = ["set_device %s%s -name %s" % (a.part, " -device_version " + a.device_version if a.device_version else "", a.device_name)]
    incdirs = []
    # the macros of nano20k_defs.core must be seen by every file (the CPU cores come first in the FuseSoC order and read ROM file
    # names from macros): move its files to the front
    files = sorted(edam["files"], key=lambda f: 0 if str(f.get("core", "")).startswith("yshestakov:boards:nano20k_defs") else 1)
    for f in files:
        name = f["name"]
        ft = f.get("file_type", "")
        if name.endswith(".gowinip"):
            # the marker of a Gowin IP (lib/gowin_sdrc): the encrypted files are read in place from the Gowin installation
            ipdir = os.path.join(os.environ.get("GOWIN_IDE", "/opt/gowin/IDE"), "ipcore", "SDRC_EMB", "data", "GENERAL")
            for n in IP_FILES:
                if not os.path.exists(os.path.join(ipdir, n)):
                    sys.exit("Gowin IP file not found: %s (set GOWIN_IDE)" % os.path.join(ipdir, n))
                lines.append('add_file -type verilog "%s"' % os.path.join(ipdir, n))
            if ipdir not in incdirs:
                incdirs.append(ipdir)
            continue
        if f.get("is_include_file"):
            d = f.get("include_path") or os.path.dirname(name)
            if d not in incdirs:
                incdirs.append(d)
            continue
        if ft in ("verilogSource", "systemVerilogSource"):
            lines.append('add_file -type verilog "%s"' % name)
        elif ft == "CST":
            lines.append('add_file -type cst "%s"' % name)
        elif ft == "SDC":
            lines.append('add_file -type sdc "%s"' % name)
        elif ft == "tclSource":
            lines.append('source "%s"' % name)
        # user files (memory images) are copied to the work root by FuseSoC, nothing to add
    if incdirs:
        lines.append('set_option -include_path "%s"' % ";".join(incdirs))
    lines.append("set_option -top_module %s" % edam["toplevel"])
    # wb_mem clears and fills its RAM in loops of 2**ADDR_WIDTH iterations (8192 for 16 KB); the default limit is 2000
    lines.append("set_option -looplimit %d" % a.looplimit)
    # the SoC is plain Verilog 2005; the rest are the defaults
    for o in a.option:
        lines.append("set_option %s" % o)
    lines.append("run %s" % a.steps)
    open(a.out, "w").write("\n".join(lines) + "\n")
    print("wrote", a.out, "(%d lines)" % len(lines))


if __name__ == "__main__":
    sys.exit(main())
