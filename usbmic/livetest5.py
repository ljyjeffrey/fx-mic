"""Live test of the v5 interrupt code on a mic that is running v4: code, ring and state sit in a Python
bytearray, the DMA_IRQ_3 vector points at it for 4 s while the Mac records, then it is restored.
Nothing is written to flash."""
import importlib.machinery, importlib.util, os, signal, re, subprocess, time, sys
signal.alarm(150)
HERE = os.path.dirname(os.path.abspath(__file__)); OUT = sys.argv[1]; FLAGS = tuple(sys.argv[2:]); TONE = "-DTESTPATTERN" not in FLAGS
l = importlib.machinery.SourceFileLoader('fc', os.path.expanduser('~/.local/bin/fxmic-config'))
m = importlib.util.module_from_spec(importlib.util.spec_from_loader('fc', l)); l.exec_module(m)
spec = importlib.util.spec_from_file_location("b", os.path.join(HERE, "build.py")); bld = importlib.util.module_from_spec(spec); spec.loader.exec_module(bld)
mic = lambda lines, wait=4: m.mic_lines(lines, wait=wait).replace("\r", "")
rec = None
m.ptt(False)
try:
    out = mic(["import uctypes, binascii, time, test", "_umb = bytearray(0x2200)", "print('ADDR', uctypes.addressof(_umb))"])
    A = (int(re.search(r"ADDR (\d+)", out).group(1)) + 7) & ~7
    _, ram, syms = bld.compile_c(("-DRING_ADDR=%d" % A, "-DS_ADDR=%d" % (A + 0x1e00)) + FLAGS)
    code_at = A + 0x1800; assert len(ram) <= 0x600 and A + 0x1e30 <= A + 0x2200 - 8
    lines = ["uctypes.bytearray_at(%d,%d)[:]=binascii.unhexlify('%s')" % (code_at + i, len(ram[i:i+48]), ram[i:i+48].hex()) for i in range(0, len(ram), 48)]
    lines.append("print('CODE', binascii.hexlify(uctypes.bytearray_at(%d,%d)).decode())" % (code_at, len(ram)))
    assert re.search(r"CODE ([0-9a-f]+)", mic(lines)).group(1) == ram.hex(), "code readback mismatch"
    src = """R=lambda a: uctypes.struct(a,{'v':0|uctypes.UINT32})
V=R(0x20000074); X4=R(0x2007ee1c); BS=R(0x50110058); C=R(0x50100020); B=R(0x501000a0)
T=lambda i: R(%d+4*i).v
F=uctypes.bytearray_at(%d,4)
old=V.v
assert old==0x2007ee41
x0=X4.v
V.v=%d
time.sleep_ms(100)
F[0]=1
time.sleep_ms(50)
b0=(T(7),T(12))
time.sleep(4)
r=(T(7)-b0[0],T(12)-b0[1],T(8),T(9),T(6))
F[0]=0
time.sleep_ms(20)
V.v=old
print('LIVE5 restored', V.v==old, 'xfers/frames/under/skip/blocks', r, 'v4xfers', x0, X4.v, 'bs', hex(BS.v), 'ctrl', hex(C.v), 'buf', hex(B.v))
""" % (A + 0x1e00, A + 0x1e00 + 44, code_at + syms["ram:audio_isr"] | 1)
    mic(["_c=[]"] + ["_c.append(%r)" % ln for ln in src.splitlines()] + (["test.audio('testleft')"] if TONE else []))
    rec = subprocess.Popen([os.path.join(HERE, "tools", "halrec"), "8", OUT])
    time.sleep(2)
    out = mic(["exec(chr(10).join(_c))"], wait=9)
    print("\n".join(x for x in out.splitlines() if x.startswith(("LIVE5", "Trace", "Assert", "  File"))) or out[-600:])
finally:
    time.sleep(0.5)
    if rec:
        try: rec.wait(timeout=15)
        except Exception: rec.kill()
    for cmd in (["test.audio('normal')"], ["del _umb"]):
        try: mic(cmd, wait=2)
        except Exception as e: print("cleanup:", cmd, e)
    m.ptt(True)
