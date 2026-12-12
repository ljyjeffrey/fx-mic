# Firmware notes

What I learned about the EP-2350's firmware (version 1.0.9) while making it a USB microphone and giving it a second preset bank. Addresses are for 1.0.9 only. Everything here comes from one mic; where something was never confirmed, it says so.

## The machine

- An RP2350 running MicroPython (v1.26.0-preview). Over USB-C it shows a serial port with a Python prompt and a small FAT disk.
- The firmware image is not encrypted and not signed (a picobin `IMAGE_DEF` with no hash or signature), so a patched image boots.
- Flash, 2 MB: code from `0x0` to about `0xC0000`, blank from `0xC0000` to `0xE0000`, a ROMFS (`/rom`) at `0xE0000`, the FAT disk (`/fat`) after it.
- teenage engineering's startup code is frozen into the firmware as the module `teenage`. `/rom/main.py` is only a copy and never runs.
- The handle is the power-on switch. GPIO2 holds the power on: the firmware raises it first thing and drops it when the batteries are flat or after an idle timeout on battery (never while USB power is present).
- The small button above the USB-C port is the chip's reset pin. Double-click it for the RP2350 boot ROM's update mode. The handle has to stay held while the chip is in reset or in the boot ROM, or the power drops.
- A 4 ms watchdog is fed from the audio interrupt. Anything that stops that interrupt for 4 ms resets the mic, and a reset with nobody holding the handle leaves it off. One squeeze brings it back.

## Sound path

- Audio moves in blocks of 32 stereo frames of 32-bit samples, about 1757 blocks a second: **56.25 kHz**, not 48.
- A DMA interrupt handler picks the finished half of a ping-pong buffer and calls the effect chain, which ends in a test-mode override (`test.audio('passthrough')` bypasses every effect).
- At boot, crt0 copies flash `0x100b06dc–0x100b8f0c` into RAM at `0x20000110`. The audio handler and the effect chain run from that RAM copy, so audio keeps going during flash writes.
- The mic's own gate is the handle: no sound flows unless it is pushed. That carries over to USB.

## The USB microphone patch (`usbmic/`)

The patch adds a USB Audio Class 1 microphone (mono, 48 kHz, 16-bit, interfaces 3–4, isochronous endpoint `0x84`) beside the serial port and the disk. `build.py` changes five things in the firmware and puts its own code in the blank flash at `0xC0000`:

1. The audio interrupt's handler pointer (`0x10028d58`) now points at a small routine in RAM that calls the original handler, then takes the finished block.
2. An empty entry in crt0's copy table (`0x100001b4`) copies that routine from flash into RAM at boot.
3. The USB configuration descriptor pointer (`0x100264cc`) points at a descriptor with the microphone added.
4. An unused TinyUSB driver slot (`0x10026614`) becomes the microphone's driver.
5. The MicroPython heap ends 8 KB earlier (`0x10027054`), which frees RAM for an audio ring and state.

Each block is resampled 56250 → 48000 into an 8 KB ring. The audio interrupt itself puts each 96-byte packet straight into the endpoint's hardware buffer. The resampling ratio follows how full the ring is, so the mic's clock and the Mac's never drift into a repeated or skipped packet.

### What went wrong on the way

- **v1** patched code inside the range that runs from RAM. The mic had no USB at all until the original was restored. `build.py` now refuses any patch in that range.
- **v2** worked but sounded terrible. Its 96-byte packets were sent as multi-packet transfers, and this TinyUSB build writes the second buffer 64 bytes on while the RP2350's isochronous hardware reads it at 128. Every packet lost a third of its samples. One packet per transfer avoids it.
- **v3** (32 kHz, 64-byte packets) never came up on USB. The cause was not found. The restore file copied fine but the mic stayed off USB until a battery came out.
- **v4** sent one packet per transfer from TinyUSB's completion callback. That callback runs from MicroPython's scheduler and is often more than 1 ms late: about 11% of frames were lost.
- **v5**, the current one, sends from the audio interrupt and hides the endpoint's completions from TinyUSB (otherwise its interrupt handler panics).

### Writing flash from the mic's own prompt

`inplace.py` rewrites the patch's flash sector without update mode and without a reset. `rp2.Flash(start=0, len=4096)` makes a small object holding a flash base address; pointing that at another sector makes `writeblocks` erase and program it through the firmware's own flash driver. The audio interrupt keeps running during the write, so the watchdog stays fed.

### Rules learned the hard way

- **Never write flash while a test tone is on** (`test.audio('testleft')` or `'testright'`). The tone calls a sine routine that lives in flash, from the audio interrupt. A flash write then faults and resets the mic. Normal mode is safe: saving presets during a USB recording was tested and lost no samples.
- **Never soft-reboot the mic** (Ctrl-D) and never import `teenage` at the prompt. Both froze it or dropped it off USB.
- Testing `@micropython.viper` or `asm_thumb` code at the prompt also dropped it off USB.
- Don't judge the stream with ffmpeg's avfoundation input: it silently drops whole buffers. `tools/halrec` records through CoreAudio and reports gaps.
- A 1 kHz tone has exactly 48 samples per packet, so it cannot show a lost or repeated packet. `patterntest.py` sends a counter instead and checks every sample.
- The mic's MicroPython has no `machine`, `gc` or `hashlib`, and its heap is small.

## The second preset bank (`romfs/os.py`, `banks.py`)

The effect engine has four preset slots. `banks.py`, which the editor writes to the mic's disk, replaces the button handler: a tap on the orange button still goes to the next preset, a hold of about 0.8 s flips between bank A and bank B and refills the four slots from `banks.json`. The light blinks once for A and twice for B.

To start it at power-on without a Mac, `os.py` goes into `/rom`. MicroPython lets a file there extend the built-in `os` module, and the frozen startup code imports `os` first. `os.py` wraps `chdir`; when the startup code registers its button handler, it runs `/fat/banks.py`. If anything fails, the original handler stays.

The image I deployed was the mic's own `/rom` files plus `os.py`, written with `mpremote connect <port> resume romfs deploy <image>` (`resume` avoids a reset). Keep the original image: deploying it again is the undo. A firmware update may wipe the hook.

One more thing the mic doesn't tell you: every preset needs `"trigger": {"row": <its SAMPLE row>}`, or the sample button is silent while that effect is on. The editor adds it.

## What the app reads from the mic

The app runs a small loop at the mic's prompt that prints one line per change:

| Line | Meaning |
| --- | --- |
| `H1` / `H0` | handle squeezed / let go |
| `A`, `B`, `C` + `1` / `0` | the three buttons (`ui.sw(0..2)`) |
| `V0`–`V24` | handle position |
| `Q0`–`Q12`, `S1` / `S0` | shake level, shake on / off |
| `P<bank>,<effect>,<sample>` | which preset and sample are selected |

`ui.sw(0)` is the bottom (play) button. Which of the other two indexes is which button, and the shake thresholds, were not confirmed by a real press.

## Not known

- Why v3 never came up.
- Why two heavy presets (PIXIE, ROBOT) sometimes restart the mic at high input level: processor load or battery power.
- Why the mic's disk once stopped answering the Mac until the mic dropped off USB by itself.
