"""drifttest.py <seconds> <out.s16>: record for a while (real audio path) and sample the driver's ring
fill level every 10 s, to see how fast the mic's audio clock and the Mac's USB clock drift apart."""
import os, re, subprocess, sys, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [HERE, os.path.join(HERE, "tools")]
import repl
secs, out = float(sys.argv[1]), sys.argv[2]
names = "magic wi wc rc frac prev blocks xfers under skip starts flags frames lastf pat avg".split()
LINE = "print('S', [uctypes.struct(0x2007ee00+4*i,{'v':0|uctypes.UINT32}).v for i in range(16)])"
def counters():
    o = repl.raw(["import uctypes", LINE], wait=4)
    return dict(zip(names, eval(re.search(r"^S (\[.*\])", o.replace("\r", ""), re.M).group(1))))
repl.m.ptt(False)
try:
    p = subprocess.Popen([os.path.join(HERE, "tools", "halrec"), str(secs), out], stdout=subprocess.PIPE, text=True)
    time.sleep(2); t0 = time.time(); c0 = counters()
    while time.time() - t0 < secs - 6:
        time.sleep(10); c = counters()
        fill = ((c["wc"] - c["rc"]) & 0xffffffff) * 48 + c["wi"] % 48
        if fill > 1 << 31: fill -= (1 << 32) * 48
        print("t=%5.1f s  fill %4d samples  packets %d  frames %d  under %d  skip %d  smoothed fill %d" % (time.time() - t0, fill, c["xfers"] - c0["xfers"], c["frames"] - c0["frames"], c["under"] - c0["under"], c["skip"] - c0["skip"], c["avg"] >> 8), flush=True)
    print(p.communicate(timeout=30)[0].strip())
finally:
    repl.m.ptt(True)
