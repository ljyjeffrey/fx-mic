"""Build the USB-microphone patch for EP-2350 firmware 1.0.9 from the verified flash backup.
Output: ep2350-1.0.9-usbmic.uf2 (writes flash 0x000000-0x0C0FFF only; code area and disk untouched)
and ep2350-1.0.9-ORIGINAL-restore.uf2 (the same area as it is in the backup, to undo the patch)."""
import struct, subprocess, hashlib, os
HERE = os.path.dirname(os.path.abspath(__file__))
BACKUP = os.path.expanduser("~/.local/share/fxmic/firmware-backup/ep2350-1.0.9-flash-2MB.bin")
B = 0x10000000
BASE = 0x100C0000            # blank flash between the firmware and ROMFS (0x100E0000)
END = 0x100C1000             # last byte (exclusive) the UF2 writes

def compile_c(extra=()):
    o = os.path.join(HERE, "usbmic.o")
    subprocess.run(["xcrun", "clang", "--target=thumbv8m.main-none-eabi", "-mcpu=cortex-m33", "-mfloat-abi=hard",
                    "-mthumb", "-Os", "-ffreestanding", "-fno-pic", "-fno-jump-tables", "-fno-builtin",
                    "-fno-unwind-tables", "-fno-asynchronous-unwind-tables", "-Wall", "-Werror",
                    *extra, "-c", os.path.join(HERE, "usbmic.c"), "-o", o], check=True)
    e = open(o, "rb").read()
    shoff, = struct.unpack_from("<I", e, 0x20); shnum, shstrndx = struct.unpack_from("<HH", e, 0x30)
    secs = [struct.unpack_from("<10I", e, shoff + 40 * i) for i in range(shnum)]
    name = lambda off, tab: e[tab + off: e.index(b"\0", tab + off)].decode()
    shstr = secs[shstrndx][4]
    by = {name(s[0], shstr): (i, s) for i, s in enumerate(secs)}
    for n, (i, s) in by.items():   # only .text may hold code or data; nothing may need relocating
        assert "exidx" in n or not (n.startswith((".rel", ".data", ".bss", ".rodata")) and s[5]), "unexpected section " + n  # unwind tables are not loaded
    ti, text = by[".text"][0], e[by[".text"][1][4]: by[".text"][1][4] + by[".text"][1][5]]
    sec = lambda n: (by[n][0], e[by[n][1][4]: by[n][1][4] + by[n][1][5]])
    (r1i, ram1), (r2i, ram2) = sec(".ram1"), sec(".ram2")
    sym = by[".symtab"][1]; strtab = secs[sym[6]][4]
    syms = {}
    for k in range(sym[5] // 16):
        st_name, st_value, st_size, st_info, st_other, st_shndx = struct.unpack_from("<IIIBBH", e, sym[4] + 16 * k)
        if st_shndx == ti and st_info & 0xf == 2: syms[name(st_name, strtab)] = st_value & ~1
        if st_shndx == r1i and st_info & 0xf == 2: syms["ram1:" + name(st_name, strtab)] = st_value & ~1
        if st_shndx == r2i and st_info & 0xf == 2: syms["ram2:" + name(st_name, strtab)] = st_value & ~1
    return text, ram1, ram2, syms

def config_descriptor(orig):
    """TE's CDC+MSC configuration descriptor with a UAC1 mono 48 kHz 16-bit microphone added (interfaces 3 and 4)."""
    ac_cs = bytes.fromhex("0c2402010102000100000000"   # input terminal 1: microphone, 1 channel
                          "0924030201010001 00".replace(" ", ""))   # output terminal 2: USB streaming, from 1
    ac_hdr = bytes([9, 0x24, 1, 0x00, 0x01]) + struct.pack("<H", 9 + len(ac_cs)) + bytes([1, 4])
    audio = (bytes([8, 0x0B, 3, 2, 1, 1, 0, 0])                 # IAD: interfaces 3-4, audio
             + bytes([9, 4, 3, 0, 0, 1, 1, 0, 0])               # AudioControl
             + ac_hdr + ac_cs
             + bytes([9, 4, 4, 0, 0, 1, 2, 0, 0])               # AudioStreaming alt 0 (idle)
             + bytes([9, 4, 4, 1, 1, 1, 2, 0, 0])               # AudioStreaming alt 1 (streaming)
             + bytes([7, 0x24, 1, 2, 1, 1, 0])                  # AS general: terminal 2, PCM
             + bytes([11, 0x24, 2, 1, 1, 2, 16, 1]) + (48000).to_bytes(3, "little")   # 1 ch, 16-bit, 48 kHz
             + bytes([9, 5, 0x84, 0x05, 96, 0, 1, 0, 0])        # EP 0x84 IN, isochronous async, 96 bytes, every 1 ms (one packet per transfer, see usbmic.c)
             + bytes([7, 0x25, 1, 0, 0, 0, 0]))                 # CS endpoint
    total = struct.unpack_from("<H", orig, 2)[0]
    assert orig[1] == 2 and orig[4] == 3 and total == len(orig)
    new = bytearray(orig + audio)
    struct.pack_into("<H", new, 2, len(new)); new[4] = 5
    return bytes(new)

def check_descriptor(d):
    i, itfs, eps = 0, set(), []
    while i < len(d):
        L, t = d[i], d[i + 1]
        assert L >= 2 and i + L <= len(d), "bad length at %d" % i
        if t == 4: itfs.add(d[i + 2])
        if t == 5: eps.append(d[i + 2])
        i += L
    assert i == len(d) == struct.unpack_from("<H", d, 2)[0] and d[4] == len(itfs) == 5, (i, len(d), itfs)
    assert len(eps) == len(set(eps)), "endpoint used twice"
    return itfs, eps

def b_w(src, dst):
    """Thumb-2 B.W (T4) at src jumping to dst."""
    off = dst - (src + 4); assert -(1 << 24) <= off < (1 << 24) and off % 2 == 0
    S = (off >> 24) & 1; I1 = (off >> 23) & 1; I2 = (off >> 22) & 1
    J1 = (~I1 ^ S) & 1; J2 = (~I2 ^ S) & 1
    hi = 0xF000 | (S << 10) | ((off >> 12) & 0x3FF); lo = 0x9000 | (J1 << 13) | (J2 << 11) | ((off >> 1) & 0x7FF)
    return struct.pack("<HH", hi, lo)

def main():
    img = bytearray(open(BACKUP, "rb").read())
    assert hashlib.sha256(img).hexdigest() == open(BACKUP + ".sha256").read().split()[0], "backup changed"
    orig = bytes(img[: END - B])
    w = lambda a: struct.unpack_from("<I", img, a - B)[0]
    def patch(a, old, new):
        # crt0 copies flash 0x100b06dc-0x100b8f0c to RAM and runs it there: never patch inside that copy
        lo, hi = w(0x100001a8), w(0x100001a8) + (w(0x100001b0) - w(0x100001ac))
        assert (lo, hi) == (0x100b06dc, 0x100b8f0c) and not (lo <= a < hi), "patch at %x lands in code run from RAM" % a
        assert bytes(img[a - B: a - B + len(old)]) == old, "unexpected bytes at %x" % a
        img[a - B: a - B + len(new)] = new
    assert all(x == 0xFF for x in img[BASE - B: END - B]), "patch area not blank"

    text, ram1, ram2, syms = compile_c()
    # Every word outside sector 0xC0000 is the same as in v4, so v4 -> v5 only rewrites that one sector
    # (done from the mic's prompt, see inplace.py). That fixes: stage 1 at RAM 0x2007ee40-0x2007ef60, copied
    # by crt0 from 0x100C0600; stage 2 at RAM 0x2007e800-0x2007ee00, copied from 0x100C0A00 by install().
    RAM1, RAM1_END, RAM2 = 0x2007ee40, 0x2007ef60, 0x2007e800
    assert syms["ram1:audio_isr"] == 0 and syms["ram2:stage2"] == 0, "entry points must be first in their sections"
    assert len(ram1) <= RAM1_END - RAM1 - 4 and len(ram2) <= 0x600, (len(ram1), len(ram2))
    ram1 = ram1 + b"\0" * (RAM1_END - RAM1 - len(ram1))   # the last word is RAM2_FLAG: zero at every boot
    ram2 = ram2 + b"\0" * (0x600 - len(ram2))
    cfg = config_descriptor(bytes(img[0x3eeda: 0x3eeda + 98]))
    check_descriptor(cfg)
    drv_at, cfg_at = BASE + 0x800, BASE + 0x840
    assert len(text) < 0x800
    drv = struct.pack("<8I", 0, BASE + syms["d_init"] | 1, 0, BASE + syms["d_reset"] | 1, BASE + syms["d_open"] | 1,
                      BASE + syms["d_control"] | 1, BASE + syms["d_xfer"] | 1, 0)
    ram1_src, ram2_src = BASE + 0x600, BASE + 0xA00
    assert len(text) <= 0x600 and cfg_at + len(cfg) <= ram2_src and ram2_src + len(ram2) == END
    for a, data in ((BASE, text), (ram1_src, ram1), (drv_at, drv), (cfg_at, cfg), (ram2_src, ram2)):
        img[a - B: a - B + len(data)] = data

    # 1. audio DMA_IRQ_3 handler registration (irq_set_exclusive_handler literal): TE's RAM handler -> audio_isr,
    #    which calls TE's handler and then copies the finished block
    patch(0x10028d58, struct.pack("<I", 0x20000215), struct.pack("<I", RAM1 | 1))
    # 1b. crt0 copy table: the empty scratch_x entry (src 0x100b8f0c, 0x20080000..0x20080000) now copies
    #     audio_isr from flash into RAM at boot, before main() registers the handler
    patch(0x100001b4, struct.pack("<3I", 0x100b8f0c, 0x20080000, 0x20080000), struct.pack("<3I", ram1_src, RAM1, RAM1_END))
    # 2. tud_descriptor_configuration_cb: builtin descriptor -> descriptor with the microphone
    patch(0x100264cc, struct.pack("<I", 0x1003eeda), struct.pack("<I", cfg_at))
    # 3. usbd_app_driver_get_cb: unused MicroPython runtime driver -> microphone driver
    patch(0x10026614, struct.pack("<I", 0x1003ef50), struct.pack("<I", drv_at))
    # 4. main(): GC heap end 0x2007f000 -> 0x2007d000, freeing 8 KB for the audio ring and state
    patch(0x10027054, struct.pack("<I", 0x2007f000), struct.pack("<I", 0x2007d000))

    out = os.path.join(HERE, "ep2350-1.0.9-usbmic.bin")
    open(out, "wb").write(img[: END - B])
    # UF2 for the RP2350 boot drive: family rp2350-arm-s, 256-byte blocks, full 4 KB sectors only
    fam, data = 0xE48BFF59, img[: END - B]
    n = len(data) // 256
    pack = lambda d: b"".join(struct.pack("<8I", 0x0A324655, 0x9E5D5157, 0x2000, B + k * 256, 256, k, n, fam)
                              + d[k * 256:(k + 1) * 256] + b"\0" * 220 + struct.pack("<I", 0x0AB16F30) for k in range(n))
    uf2 = pack(data)
    open(os.path.join(HERE, "ep2350-1.0.9-usbmic.uf2"), "wb").write(uf2)
    # the way back: the same area exactly as it is in the backup
    open(os.path.join(HERE, "ep2350-1.0.9-ORIGINAL-restore.uf2"), "wb").write(pack(orig))
    print("flash code", len(text), "bytes; stage 1", len(ram1.rstrip(b"\0")), "bytes at", hex(RAM1), "; stage 2", len(ram2.rstrip(b"\0")), "bytes at", hex(RAM2),
          "; flash symbols", {k: hex(BASE + v) for k, v in syms.items() if ":" not in k})
    print("config descriptor", len(cfg), "bytes at", hex(cfg_at), "; driver at", hex(drv_at))
    print("UF2", n, "blocks,", len(uf2), "bytes; image sha256", hashlib.sha256(data).hexdigest()[:16])

if __name__ == "__main__":
    main()
