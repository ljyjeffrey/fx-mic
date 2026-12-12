"""patterntest.py <seconds> <out.s16> [ptt]: strict check of the USB packet path on a mic running v5.
Loads a diagnostic stage 2 into RAM only (it sends a sample counter instead of audio), records with
tools/halrec, checks that every recorded sample is the previous one + 1, then puts the real stage 2
back from flash and verifies it. Flash is not written."""
import array, collections, importlib.util, os, re, struct, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [HERE, os.path.join(HERE, "tools")]
import repl, inplace
spec = importlib.util.spec_from_file_location("b", os.path.join(HERE, "build.py")); bld = importlib.util.module_from_spec(spec); spec.loader.exec_module(bld)
secs, out = sys.argv[1], sys.argv[2]
_, _, ram2, syms = bld.compile_c(("-DTESTPATTERN",))
bld.compile_c()                                   # leave usbmic.o as the real build
assert syms["ram2:stage2"] == 0 and len(ram2) <= 0x600
ram2 += b"\0" * (-len(ram2) % 4)
mic = inplace.mic
SWAP = ["W=lambda a: uctypes.struct(a,{'v':0|uctypes.UINT32})", "assert W(0x2007ef5c).v==0x55534235 and W(0x20000074).v==0x2007ee41"]
repl.m.ptt(False)
try:
    mic(["import uctypes, binascii", "_t = bytearray(%d)" % len(ram2)] + ["_t[%d:%d]=binascii.unhexlify('%s')" % (i, min(i + 48, len(ram2)), ram2[i:i + 48].hex()) for i in range(0, len(ram2), 48)], wait=15)
    sa = int(re.search(r"A (\d+)", mic(["print('A', uctypes.addressof(_t))"])).group(1))
    assert inplace.read_mem(sa, len(ram2)) == ram2, "upload mismatch"
    # stage 1 skips stage 2 while the flag is 0, so the code can be replaced under a running interrupt
    mic(SWAP + ["W(0x2007ef5c).v=0", "uctypes.bytearray_at(0x2007e800,%d)[:]=_t" % len(ram2), "W(0x2007ef5c).v=0x55534235", "print('TEST CODE IN')"])
    try:
        if "ptt" in sys.argv[3:]: repl.m.ptt(True); print("push-to-talk agent running during the recording")
        p = subprocess.run([os.path.join(HERE, "tools", "halrec"), secs, out], capture_output=True, text=True, timeout=float(secs) + 30)
        print(p.stdout.strip(), p.stderr.strip())
        repl.m.ptt(False)
    finally:
        mic(["W(0x2007ef5c).v=0", "uctypes.bytearray_at(0x2007e800,0x600)[:]=uctypes.bytearray_at(0x100c0a00,0x600)", "W(0x2007ef5c).v=0x55534235", "del _t"])
        img = open(os.path.join(HERE, "ep2350-1.0.9-usbmic.bin"), "rb").read()
        assert inplace.read_mem(0x2007e800, 0x600) == img[0xC0A00:0xC1000], "real stage 2 not restored!"
        print("real stage 2 restored from flash and verified")
finally:
    repl.m.ptt(True)
a = array.array("h", open(out, "rb").read())
d = [((a[i + 1] - a[i] + 32768) % 65536) - 32768 for i in range(len(a) - 1)]
ev = [(i, x) for i, x in enumerate(d) if x != 1]
print("samples %d (%.2f s); steps of exactly +1: %d; other steps: %d %s" % (len(a), len(a) / 48000, len(d) - len(ev), len(ev), ev[:10]))
mid = [e for e in ev if 4800 < e[0] < len(a) - 4800]
print("RESULT:", "CLEAN (no lost, repeated or reordered sample away from the stream's ends)" if not mid and len(a) > 48000 else "GLITCHES %s" % mid[:10])
