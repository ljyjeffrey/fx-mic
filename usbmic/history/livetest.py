"""Live test of audio_isr on the unmodified firmware: code and buffers in a Python bytearray,
DMA_IRQ_3 vector pointed at it for 2 seconds, then restored. Nothing is written to flash."""
import importlib.machinery, importlib.util, os, signal, struct, re, binascii
signal.alarm(120)
HERE = os.path.dirname(os.path.abspath(__file__))
l = importlib.machinery.SourceFileLoader('fc', os.path.expanduser('~/.local/bin/fxmic-config'))
m = importlib.util.module_from_spec(importlib.util.spec_from_loader('fc', l)); l.exec_module(m)
spec = importlib.util.spec_from_file_location("b", os.path.join(HERE, "build.py")); bld = importlib.util.module_from_spec(spec); spec.loader.exec_module(bld)
def mic(lines, wait=4):
    out = m.mic_lines(lines, wait=wait).replace("\r", "")
    return out
m.ptt(False)
try:
    out = mic(["import uctypes, binascii, time", "_umb = bytearray(0x2200)", "print('ADDR', uctypes.addressof(_umb))"])
    addr = int(re.search(r"ADDR (\d+)", out).group(1)); A = (addr + 7) & ~7
    _, ram, syms = bld.compile_c(("-DRING_ADDR=%d" % A, "-DS_ADDR=%d" % (A + 0x1e00)))
    code_at = A + 0x1e40; assert 0x1e40 + len(ram) <= 0x2200 - 8
    lines = []
    for i in range(0, len(ram), 48):
        lines.append("uctypes.bytearray_at(%d,%d)[:]=binascii.unhexlify('%s')" % (code_at + i, len(ram[i:i+48]), ram[i:i+48].hex()))
    lines.append("print('CODE', binascii.hexlify(uctypes.bytearray_at(%d,%d)).decode())" % (code_at, len(ram)))
    out = mic(lines)
    assert re.search(r"CODE ([0-9a-f]+)", out).group(1) == ram.hex(), "code readback mismatch"
    isr = code_at + syms["ram:audio_isr"] | 1
    t = ("exec(\"V=uctypes.struct(0x20000074,{'v':0|uctypes.UINT32})\\nS=uctypes.struct(%d,{'m':0|uctypes.UINT32,'wi':4|uctypes.UINT32,'wc':8|uctypes.UINT32,'b':24|uctypes.UINT32})\\n"
         "old=V.v\\nassert old in (0x20000215,0x2007ee41)\\nV.v=%d\\ntime.sleep(2)\\nV.v=old\\nr=uctypes.bytearray_at(%d,5120)\\n"
         "pk=max(abs(int.from_bytes(r[i:i+2],'little')-(65536 if r[i+1]&128 else 0)) for i in range(0,5120,2))\\n"
         "print('LIVE vec', hex(V.v), 'restored', V.v==old, 'magic', hex(S.m), 'blocks', S.b, 'chunks', S.wc, 'wi', S.wi, 'peak', pk)\")") % (A + 0x1e00, isr, A)
    out = mic([t], wait=8)
    print("\n".join(x for x in out.splitlines() if x.startswith(("LIVE", "Trace", "Assert", "ERR"))) or out[-800:])
finally:
    try: mic(["del _umb"])
    except Exception as e: print("cleanup:", e)
    m.ptt(True)
