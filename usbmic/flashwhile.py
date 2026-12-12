"""flashwhile.py <out.s16>: record for 10 s (normal mode, NEVER the test tone: its sine runs from flash in the
audio interrupt, so a flash write then resets the mic; that happened 2026-12-11) and, in the middle, write and erase a blank flash
sector (0xD0000) three times, as a preset save would. Audio and USB packets must carry on."""
import os, re, subprocess, sys, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [HERE, os.path.join(HERE, "tools")]
import repl
names = "magic wi wc rc frac prev blocks xfers under skip starts flags frames lastf pat avg".split()
def counters():
    o = repl.raw(["import uctypes", "print('S', [uctypes.struct(0x2007ee00+4*i,{'v':0|uctypes.UINT32}).v for i in range(16)])"])
    return dict(zip(names, eval(re.search(r"^S (\[.*\])", o.replace("\r", ""), re.M).group(1))))
repl.m.ptt(False)
try:
    repl.raw(["import test, rp2, uctypes, time", "test.audio('normal')"])
    p = subprocess.Popen([os.path.join(HERE, "tools", "halrec"), "10", sys.argv[1]], stdout=subprocess.PIPE, text=True)
    time.sleep(3); c0 = counters()
    o = repl.raw(["W=lambda a: uctypes.struct(a,{'v':0|uctypes.UINT32})", "g=rp2.Flash(start=0,len=4096)", "a=id(g)",
                  "assert (W(a).v,W(a+4).v,W(a+8).v)==(0x1003f2d0,0x100000,0x1000)", "W(a+4).v=0xD0000",
                  "assert uctypes.bytearray_at(0x100d0000,4096)==b'\\xff'*4096", "q=bytearray(4096)", "for i in range(4096): q[i]=i&255", "", "t=time.ticks_ms()",
                  "for k in range(3): g.writeblocks(0,q); g.ioctl(6,0)", "",
                  "print('FLASHED 3x in', time.ticks_diff(time.ticks_ms(),t), 'ms; blank again:', uctypes.bytearray_at(0x100d0000,4096)==b'\\xff'*4096)", "del g, q"], wait=10)
    mt = re.search(r"FLASHED 3x in \d+ ms; blank again: \w+", o)
    assert mt and "Traceback" not in o and "Error" not in o, o[-700:]
    print(mt.group(0))
    c1 = counters()
    print("around the flash writes:", {k: c1[k] - c0[k] for k in ("xfers", "frames", "under", "skip")}, "smoothed fill", c1["avg"] >> 8)
    print(p.communicate(timeout=30)[0].strip())
finally:
    try: repl.raw(["test.audio('normal')"])
    finally: repl.m.ptt(True)
