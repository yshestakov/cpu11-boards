#!/usr/bin/env python3
"""brcheck.py A.OUT - lists the branches of a linked pdp11-aout program that leave their routine or are near the limit of 127 words (pdp11-aout-as does not report a branch that is too far).
The routine names are the ones of sdls.s / sdlib.s; the branches that "leave" a routine in a data table (pow10) are false alarms."""
import re,subprocess,sys
out=sys.argv[1]
nm=subprocess.check_output(['pdp11-aout-nm','-n',out],text=True).split('\n')
funcs=['start','sdvec','setphy','sdinit','readsec','cmd','dbg','fail','puts','crlf','put16','putdec','put8','dumpfile','dumpsec','putc','listdir','clus2lba','fatnext','chainlen','getw','chkfile','entry','trap']
starts={}
for l in nm:
    p=l.split()
    if len(p)==3 and p[2] in funcs: starts[p[2]]=int(p[0],16)
order=sorted(starts.items(), key=lambda x:x[1])
def func(a):
    f=None
    for n,s in order:
        if s<=a: f=n
    return f
dis=subprocess.check_output(['pdp11-aout-objdump','-d',out],text=True).split('\n')
bad=0; worst=0
for l in dis:
    m=re.match(r'\s*([0-9a-f]+):\s+([0-9a-f]{4})\s+(\w+)\s+([0-9a-f]+) <',l)
    if not m: continue
    a=int(m.group(1),16); op=m.group(3); t=int(m.group(4),16)
    if op in ('br','beq','bne','bcc','bcs','blo','bhis','bge','blt','bgt','ble','bpl','bmi','bhi','blos','bvc','bvs'):
        d=(t-a-2)//2; worst=max(worst,abs(d))
        if func(a)!=func(t): print("CROSS-FUNCTION", l.strip(), func(a), '->', func(t)); bad+=1
        if abs(d)>120: print("NEAR LIMIT", l.strip(), d)
print("branches checked, cross-function:",bad,"max offset words:",worst)
