#!/bin/zsh
# afterboot.sh: run after the mic has been powered on. Read-only checks plus the RAM-only pattern test; no flash writes.
cd ~/.local/share/fxmic/usbmic || exit 1
P=/usr/bin/python3
echo "== state"; $P -I tools/repl.py "import uctypes" "W=lambda a: uctypes.struct(a,{'v':0|uctypes.UINT32}).v" \
 "print('VEC %08x FLAG %08x MAGIC %08x' % (W(0x20000074), W(0x2007ef5c), W(0x2007ee00)))" \
 "print('STAGE2', uctypes.bytearray_at(0x2007e800,0x600)==uctypes.bytearray_at(0x100c0a00,0x600))" \
 "print('BANKS', globals().get('banks_boot'), globals().get('banks_error'), globals().get('bank'))" | grep "^VEC\|^STAGE2\|^BANKS\|Error"
echo "== flash"; $P -I verifyflash.py
echo "== packets"; $P -I patterntest.py 20 ${1:-/tmp}/afterboot-pattern.s16 | tail -3
echo "== sound (normal mode, 6 s)"; $P -I usbtest.py normal 6 ${1:-/tmp}/afterboot-normal.s16 | tail -2
system_profiler SPAudioDataType 2>/dev/null | grep -A3 "EP_2350" | head -5
