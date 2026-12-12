"""usbtest.py <mode> <seconds> <out.s16>: record the mic's USB audio with tools/halrec while the mic's
factory test mode is <mode> ('normal', 'testleft' = test tone, 'silence', 'passthrough'), then print the
driver's counters. State layout: see st_t in usbmic.c (0x2007ee00)."""
import os, re, subprocess, sys, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, os.path.join(HERE, "tools"))
import repl
mode, secs, out = sys.argv[1], sys.argv[2], sys.argv[3]
CNT = "print('S', [uctypes.struct(0x2007ee00+4*i,{'v':0|uctypes.UINT32}).v for i in range(16)])"
names = "magic wi wc rc frac prev blocks xfers under skip starts flags frames lastf pat avg".split()
def counters():
    o = repl.raw(["import uctypes", CNT])
    return dict(zip(names, eval(re.search(r"^S (\[.*\])", o.replace("\r", ""), re.M).group(1))))
repl.m.ptt(False)
try:
    repl.raw(["import test", "test.audio(%r)" % mode])
    c0 = counters()
    p = subprocess.run([os.path.join(HERE, "tools", "halrec"), secs, out], capture_output=True, text=True, timeout=float(secs) + 30)
    print(p.stdout.strip(), p.stderr.strip())
    c1 = counters()
    d = {k: c1[k] - c0[k] for k in ("blocks", "xfers", "frames", "under", "skip", "starts")}
    print("counters during the recording:", d, "| magic %08x flags %08x" % (c1["magic"], c1["flags"]))
finally:
    repl.raw(["test.audio('normal')"])
    repl.m.ptt(True)
