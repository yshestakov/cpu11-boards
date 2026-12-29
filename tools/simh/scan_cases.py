#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""scan_cases.py - SDSCAN.SAV (rt11/SDSCAN.MAC) against the reference tools/rt11sd_map.py on a set of cards under the SIMH model.

For every case a card is made (make_card.py, some patched), both programs read it, and the printed mappings must be the same (blanks collapsed);
for the cases that must be refused both must refuse, the INI line number must agree, and SDSCAN must not report "unit table loaded".
Environment as sd_test.sh (SIMH, RT11_BASE, RT11_SCRIPTS, WORK, MKFS_EXFAT); SDCPY=1 builds SD.SYS with the option SDCPY = 1. One system disk is prepared once (SD.SYS installed, SDSCAN built).
  scan_cases.py [case-name ...]"""
import os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, '..', '..'))
SIMH = os.environ.get('SIMH', os.path.expanduser('~/work/simh/BIN/pdp11'))
SCR = os.environ.get('RT11_SCRIPTS', os.path.expanduser('~/.claude/skills/simh-pdp11/scripts'))
WORK = os.environ.get('WORK', os.path.join(os.environ.get('TMPDIR', '/tmp'), 'scan_cases'))
BASE = os.environ['RT11_BASE']
os.makedirs(WORK, exist_ok=True)
os.chdir(WORK)

INI2 = 'SD0=A.DSK\\nSD1=B.DSK'
# name: (make_card arguments, patch of the card or None, expect: 'same' | 'refuse')
CASES = {
    'basic': (['--volume', 'A.DSK:2048', '--volume', 'B.DSK:1024', '--ini', INI2], None, 'same'),
    'cluster4k': (['--cluster', '4096', '--volume', 'A.DSK:2048', '--volume', 'B.DSK:1024', '--ini', INI2], None, 'same'),
    'cluster128k': (['--cluster', '131072', '--mb', '96', '--volume', 'A.DSK:2048', '--volume', 'B.DSK:1024', '--ini', INI2], None, 'same'),
    'ro_lower_comments': (['--volume', 'A.DSK:2048', '--volume', 'B.DSK:1024', '--ini',
                           '; units\\n\\nsd1 = b.dsk , ro   ; second\\n  SD0=a.dsk'], None, 'same'),
    'fragmented': (['--cluster', '4096', '--volume', 'A.DSK:64', '--fragment', 'F.DSK:300', '--volume', 'B.DSK:1024', '--ini',
                    'SD0=A.DSK\\nSD1=F.DSK\\nSD2=B.DSK'], None, 'same'),
    'missing_file': (['--volume', 'A.DSK:2048', '--ini', 'SD0=A.DSK\\nSD1=NONE.DSK'], None, 'same'),
    'clamp65536': (['--mb', '64', '--volume', 'A.DSK:65536', '--ini', 'SD0=A.DSK'], None, 'same'),
    'manyfiles': (['--cluster', '4096', '--volume', 'A.DSK:2048'] + sum([['--volume', 'F%02d.DSK:1' % i] for i in range(60)], [])
                  + ['--volume', 'Z.DSK:512', '--ini', 'SD0=A.DSK\\nSD1=Z.DSK'], None, 'same'),
    'fatchain': (['--fatchain', 'A.DSK:2048', '--volume', 'B.DSK:1024', '--ini', INI2], None, 'same'),
    'partial_block': (['--bytes', 'A.DSK:1000000', '--volume', 'B.DSK:1024', '--ini', INI2], None, 'same'),
    'valid_length': (['--sparse', 'A.DSK:2048:4096', '--volume', 'B.DSK:1024', '--ini', INI2], None, 'same'),
    'no_ini': (['--volume', 'A.DSK:2048'], None, 'refuse'),
    'syntax': (['--volume', 'A.DSK:2048', '--ini', 'SD0=A.DSK\\n\\nSD1 A.DSK'], None, 'refuse'),
    'duplicate': (['--volume', 'A.DSK:2048', '--ini', 'SD0=A.DSK\\nSD0=A.DSK'], None, 'refuse'),
    'name_too_long': (['--volume', 'A.DSK:2048', '--ini', 'SD0=' + 'N' * 31 + '.DSK'], None, 'refuse'),
    'gpt_type_ee': (['--volume', 'A.DSK:2048', '--ini', 'SD0=A.DSK'], ('type', 0xEE), 'refuse'),
    'type_0c': (['--volume', 'A.DSK:2048', '--ini', 'SD0=A.DSK'], ('type', 0x0C), 'same'),
    'not_exfat': (['--volume', 'A.DSK:2048', '--ini', 'SD0=A.DSK'], ('bootname',), 'refuse'),
}


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def patch(card, p):
    with open(card, 'r+b') as f:
        if p[0] == 'type':
            f.seek(446 + 4); f.write(bytes([p[1]]))
        elif p[0] == 'bootname':
            f.seek(2048 * 512 + 3); f.write(b'NTFS    ')


def prepare():
    shutil.copy(BASE, 'rt11-work.dsk')
    sdsrc = os.path.join(REPO, 'rt11', 'SD.MAC')
    if os.environ.get('SDCPY') == '1':    # SD.SYS with the option SDCPY = 1 (copy engine of the model, docs/wb-sdcopy.md)
        os.makedirs('cpy', exist_ok=True)
        txt = open(sdsrc).read()
        new = re.sub(r'^SDCPY\t= 0', 'SDCPY\t= 1', txt, flags=re.M)
        if new == txt:
            sys.exit('SDCPY option not set')
        sdsrc = os.path.abspath(os.path.join('cpy', 'SD.MAC'))
        open(sdsrc, 'w').write(new)
    for f in (sdsrc, os.path.join(REPO, 'rt11', 'SDSCAN.MAC')):
        run(['python3', SCR + '/rt11fs.py', 'put', 'rt11-work.dsk', f])
    shutil.copy(os.path.join(HERE, 'rt11.ini'), 'run.ini')
    run(['python3', os.path.join(HERE, 'make_card.py'), 'card.img', '--volume', 'A.DSK:64'])
    r = run(['python3', SCR + '/rt11_do.py', '--sim', SIMH, '--cmd-timeout', '100', 'run.ini', 'MACRO SD', 'LINK/EXECUTE:SD.SYS SD',
             'MACRO SDSCAN', 'LINK SDSCAN', 'INSTALL SD', 'DIRECTORY SDSCAN.SAV'])
    if 'SDSCAN' not in r.stdout or re.search(r'^\?MACRO', r.stdout, re.M):
        sys.exit('prepare failed:\n' + r.stdout[-1500:])
    shutil.copy('rt11-work.dsk', 'prep.dsk')


def norm(text):
    out = []
    for l in text.replace('\r', '').split('\n'):
        l = l.strip()
        if not l or l.startswith('SDSCAN: unit table'):
            continue
        if l.startswith('%SDSCAN-W-partition 1 type') or l.startswith('warning: partition 1 has type'):   # the wording differs, the warning must be there
            l = 'warning: partition type'
        if re.match(r'warning: (more than 65535|65536 blocks)', l, re.I):   # the clamp warning: the wording differs, the mapped size is compared
            l = 'warning: clamp'
        if re.match(r'warning: (the )?size( \d+)? is not a multiple of 512', l, re.I):
            l = 'warning: partial block'
        if re.match(r'warning: ValidDataLength', l, re.I):
            l = 'warning: valid length'
        out.append(re.sub(r'\s+', ' ', l).upper())   # SDSCAN prints the names upper case, the reference as written
    return out


def one(name):
    args, pat, expect = CASES[name]
    subprocess.run(['python3', os.path.join(HERE, 'make_card.py'), 'card.img'] + args, check=True, capture_output=True)
    if pat:
        patch('card.img', pat)
    shutil.copy('prep.dsk', 'rt11-work.dsk')
    ini = open(os.path.join(HERE, 'rt11.ini')).read()
    open('run.ini', 'w').write(ini)
    r = run(['python3', SCR + '/rt11_do.py', '--sim', SIMH, '--cmd-timeout', '100', 'run.ini', 'LOAD SD', 'RUN SDSCAN'])
    m = re.search(r'^\.RUN SDSCAN\n(.*?)\n\.\n', r.stdout, re.S | re.M)
    got = m.group(1) if m else r.stdout[-800:]
    ref = run(['python3', os.path.join(REPO, 'tools', 'rt11sd_map.py'), 'scan', 'card.img'])
    refout = ref.stdout + ref.stderr
    loaded = 'unit table loaded' in got
    if expect == 'refuse':
        ok = ref.returncode != 0 and not loaded and '?SDSCAN-F' in got
        a, b = re.search(r'line (\d+)', got), re.search(r'line (\d+)', refout)
        if a or b:
            ok = ok and a and b and a.group(1) == b.group(1)
        return ok, got, refout
    g, w = norm(got), norm(refout)
    # the reference of a unit that cannot be mapped prints the reason after the name: same wording in SDSCAN
    return (g == w and loaded), got, refout   # the reference exits 2 when a unit is not mapped, the table is still loaded


def main():
    names = sys.argv[1:] or list(CASES)
    prepare()
    bad = 0
    for n in names:
        ok, got, ref = one(n)
        print('%-20s %s' % (n, 'ok' if ok else 'FAILED'))
        if not ok:
            bad += 1
            print('--- SDSCAN:\n' + got + '\n--- rt11sd_map.py:\n' + ref)
    sys.exit(1 if bad else 0)


main()
