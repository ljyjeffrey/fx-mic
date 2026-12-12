"""verifyflash.py: read the mic's flash 0x000000-0x0C1000 back over the prompt and compare it with
ep2350-1.0.9-usbmic.bin (the image the UF2 holds). Read-only."""
import os, re, sys, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [HERE, os.path.join(HERE, "tools")]
import repl
img = open(os.path.join(HERE, "ep2350-1.0.9-usbmic.bin"), "rb").read(); N = len(img)
repl.m.ptt(False)
try:
    t = time.time()
    out = repl.raw(["import uctypes, binascii", "for i in range(0,%d,512): print('M', binascii.hexlify(uctypes.bytearray_at(0x10000000+i,512)).decode())" % N, ""], wait=240)
    data = bytes.fromhex("".join(re.findall(r"^M ([0-9a-f]{1024})\r?$", out, re.M)))
    print("read %d of %d bytes in %.0f s" % (len(data), N, time.time() - t))
    bad = [i for i in range(min(len(data), N)) if data[i] != img[i]]
    print("IDENTICAL to the image" if len(data) == N and not bad else "DIFFERENT: %d bytes, first at %s" % (len(bad), [hex(x) for x in bad[:8]]))
finally:
    repl.m.ptt(True)
