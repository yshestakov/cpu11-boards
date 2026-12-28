#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Mutations of the copy engine in wb_sdio.v: wb_sdcopy_tb (+ff) must FAIL for every one of them (CAUGHT). A mutation that still passes is MISSED.
usage: wb_sdcopy_mut.py [-j N] [number ...]      scratch: $SCRATCH (default ~/work/tmp/copy-mut); one tb run takes a few minutes"""
import os, subprocess, sys, concurrent.futures as cf

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, '..', 'rtl', 'wb_sdio.v')
W = os.environ.get('SCRATCH', os.path.expanduser('~/work/tmp/copy-mut'))

M = [   # (name, old text (exactly once), new text)
 ("halves swapped", "assign cp_dat_o = (est == E_M1) ? cw[31:16] : cw[15:0];", "assign cp_dat_o = (est == E_M1) ? cw[15:0] : cw[31:16];"),
 ("address step 4 bytes", "cadr <= cadr + 1'b1;", "cadr <= cadr + 2'd2;"),
 ("GO accepted while BUSY", "if (go & (est == E_IDLE)) begin", "if (go) begin"),
 ("count off by one", "if (ccnt == 8'd1) begin est <= E_IDLE; cdone <= 1'b1; cev <= 1'b1; end", "if (ccnt == 8'd2) begin est <= E_IDLE; cdone <= 1'b1; cev <= 1'b1; end"),
 ("no wait for the ack", "else if (cp_ack_i)", "else if (1'b1)"),
 ("CPINT lost when a clear collides", "if (cp_ev) csr_cp  <= 1'b1;", "if (cp_ev & ~(csr_wr & wb_dat_i[4])) csr_cp  <= 1'b1;"),
 ("no timeout", "if (tmo == 8'd255) begin est", "if (1'b0) begin est"),
 ("timeout counts without the grant", "else if (cp_gnt_i)", "else if (1'b1)"),
 ("no I/O page check", "wire        io_page = &cadr[ADDR_W-1:13];", "wire        io_page = 1'b0;"),
 ("FIFO read during BUSY not an error", "(~wb_we_i & ~hi & (wb_adr_i[5:3] == 3'b001 || swp_sel))", "1'b0"),
 ("CMD write during BUSY not an error", "((wb_we_i & hi & (wb_adr_i[5:2] == 4'd0)) |", "(1'b0 |"),
 ("CPINT cannot be cleared", "if (wb_dat_i[4]) csr_cp  <= 1'b0;", ""),
 ("INIT does not stop the engine", "if (wb_rst_i || init_i)                                  // the INIT of the CPU", "if (wb_rst_i)                                  // the INIT of the CPU"),
 ("engine takes the port with a CPU request pending", "E_REQ: if (state == S_IDLE && !(wb_cyc_i && wb_stb_i)) est <= E_RD;", "E_REQ: if (state == S_IDLE) est <= E_RD;"),
 ("FIFO select ignored", "assign sd_reg   = e_own ? {3'b001, cb} : reg_n;", "assign sd_reg   = e_own ? {3'b001, 1'b0} : reg_n;"),
 ("address high bits not written", "else cadr[ADDR_W-1:16] <= wb_dat_i[ADDR_W-17:0];", "else cadr[ADDR_W-1:16] <= cadr[ADDR_W-1:16];"),
 ("DONE not cleared by GO", "begin cb <= wb_dat_i[1]; cdone <= 1'b0; est <= E_REQ; end", "begin cb <= wb_dat_i[1]; est <= E_REQ; end"),
 ("count not written", "if (r_cnt & ~hi & (est == E_IDLE)) ccnt <= wb_dat_i[7:0];", ""),
 ("ERR does not set CPINT", "if (viol | bad) begin cerr <= 1'b1; cev <= 1'b1; end", "if (viol | bad) begin cerr <= 1'b1; end"),
]

def build(i):
    name, old, new = M[i]
    s = open(SRC).read()
    if s.count(old) != 1:
        return None
    p = os.path.join(W, 'm%d.v' % (i + 1))
    open(p, 'w').write(s.replace(old, new))
    return p

def run(i):
    p = build(i)
    if p is None:
        return i, 'NOTFOUND'
    r = subprocess.run([os.path.join(HERE, 'run_copy_tb.sh'), p, '+ff'], capture_output=True, text=True, env=dict(os.environ, SCRATCH=W))
    out = r.stdout + r.stderr
    if 'COMPILE FAILED' in out: return i, 'COMPILE'
    return i, ('MISSED' if '\nPASS' in out or out.startswith('PASS') else 'CAUGHT')

if __name__ == '__main__':
    a = sys.argv[1:]; j = 2
    if a[:1] == ['-j']: j = int(a[1]); a = a[2:]
    os.makedirs(W, exist_ok=True)
    todo = [int(x) - 1 for x in a] or range(len(M))
    bad = 0
    with cf.ThreadPoolExecutor(j) as ex:
        for i, res in ex.map(run, todo):
            print('%-8s %2d %s' % (res, i + 1, M[i][0]), flush=True)
            bad += res != 'CAUGHT'
    print('%d mutations, %d not caught' % (len(list(todo)), bad))
    sys.exit(1 if bad else 0)
