"""inplace.py: put the USB-microphone patch on a running mic with nobody touching it. No update mode, no reset.

Works on a mic whose firmware already has the five patched words of v4/v5 (checked first): then only flash
sector 0xC0000 differs. The sector is written through the mic's own flash driver from its MicroPython prompt
(a private rp2.Flash object whose base is pointed at 0xC0000; TE's driver keeps audio and the 4 ms watchdog
running during the write), and the new interrupt code is then loaded into RAM exactly as a cold start would.

Usage: inplace.py            write ep2350-1.0.9-usbmic.bin's sector and load it
       inplace.py <file>     write a saved 4096-byte sector instead (e.g. sector-c0000-v4.bin) - flash only,
                             the RAM code is NOT reloaded (that sector's layout is unknown): power-cycle after
The sector that was on the mic is saved first as sector-c0000-<time>.bin."""
import importlib.machinery, importlib.util, os, re, struct, sys, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "tools"))
import repl
B, SEC = 0x10000000, 0xC0000
MAGIC = 0x55534235

def mic(lines, wait=8):
    out = repl.raw(lines, wait=wait).replace("\r", "")
    if "DONE\n" not in out or "Traceback" in out:
        raise OSError("mic said:\n" + out[-900:])
    return out

def read_mem(addr, n):
    out = mic(["import uctypes, binascii"] + ["print('M', binascii.hexlify(uctypes.bytearray_at(%d,%d)).decode())" % (addr + i, min(256, n - i)) for i in range(0, n, 256)], wait=12)
    data = bytes.fromhex("".join(re.findall(r"^M ([0-9a-f]+)$", out, re.M)))
    assert len(data) == n, (len(data), n)
    return data

def main():
    img = open(os.path.join(HERE, "ep2350-1.0.9-usbmic.bin"), "rb").read()
    own = len(sys.argv) < 2
    new = img[SEC:SEC + 4096] if own else open(sys.argv[1], "rb").read()
    assert len(new) == 4096
    repl.m.ptt(False)
    try:
        # the words outside the sector that the sector's layout depends on must already be on the mic
        for a, n in ((0x100001a8, 36), (0x10028d58, 4), (0x100264cc, 4), (0x10026614, 4), (0x10027054, 4)):
            assert read_mem(a, n) == img[a - B: a - B + n], "word at %x on the mic differs from the image: needs a full UF2 flash" % a
        old = read_mem(B + SEC, 4096)
        keep = os.path.join(HERE, "sector-c0000-%s.bin" % time.strftime("%Y%m%d-%H%M%S"))
        open(keep, "wb").write(old); print("saved the mic's current sector to", keep)
        if old == new and not own:
            print("sector already identical"); return
        mic(["_s = bytearray(4096)"] + ["_s[%d:%d]=binascii.unhexlify('%s')" % (i, i + 48 if i + 48 < 4096 else 4096, new[i:i + 48].hex()) for i in range(0, 4096, 48)], wait=15)
        out = mic(["print('A', uctypes.addressof(_s))"]); sa = int(re.search(r"A (\d+)", out).group(1))
        assert read_mem(sa, 4096) == new, "upload mismatch"
        src = """import rp2, test
test.audio('normal')
W=lambda a: uctypes.struct(a,{'v':0|uctypes.UINT32})
V=W(0x20000074)
assert V.v in (0x2007ee41,0x20000215)
g=rp2.Flash(start=0,len=4096)
a=id(g)
assert (W(a).v,W(a+4).v,W(a+8).v)==(0x1003f2d0,0x100000,0x1000)
W(a+4).v=0xC0000
V.v=0x20000215
W(0x2007ef5c).v=0
ok=uctypes.bytearray_at(0x100c0000,4096)==_s
n=0
while not ok and n<3:
    g.writeblocks(0,_s)
    ok=uctypes.bytearray_at(0x100c0000,4096)==_s
    n+=1
print('FLASH', ok, 'writes', n)
if ok and %d:
    uctypes.bytearray_at(0x2007ee40,0x120)[:]=uctypes.bytearray_at(0x100c0600,0x120)
    uctypes.bytearray_at(0x2007e800,0x600)[:]=uctypes.bytearray_at(0x100c0a00,0x600)
    uctypes.bytearray_at(0x2007ee00,0x40)[:]=bytes(0x40)
    uctypes.bytearray_at(0x2007ee2f,1)[0]=0x84
    W(0x2007ee00).v=%d
    W(0x2007ef5c).v=%d
    V.v=0x2007ee41
    print('LOADED')
del g
""" % (1 if own else 0, MAGIC, MAGIC)
        mic(["_c=[]"] + ["_c.append(%r)" % ln for ln in src.splitlines()])
        out = mic(["exec(chr(10).join(_c))"], wait=15)
        print("\n".join(x for x in out.splitlines() if x.startswith(("FLASH", "LOADED"))))
        assert "FLASH True" in out, out[-600:]
        assert read_mem(B + SEC, 4096) == new, "flash readback mismatch"
        if own:
            # RAM must now hold what a cold start produces: crt0 copies stage 1, install() copies stage 2
            assert "LOADED" in out
            s1 = read_mem(0x2007ee40, 0x120); s2 = read_mem(0x2007e800, 0x600)
            want1 = new[0x600:0x600 + 0x11c] + struct.pack("<I", MAGIC)
            assert s1 == want1 and s2 == new[0xA00:0x1000], "RAM code differs from the flash image"
            assert read_mem(0x20000074, 4) == struct.pack("<I", 0x2007ee41)
            print("flash sector written and verified; RAM code loaded and verified; audio interrupt on the new code")
        else:
            print("flash sector written and verified. RAM code NOT reloaded: the audio interrupt runs TE's handler alone until the mic is power-cycled")
        mic(["del _s, _c"])
    finally:
        repl.m.ptt(True)

if __name__ == "__main__":
    main()
