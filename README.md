# FX MIC

A Mac menu bar app for the teenage engineering EP-2350 Mic FX, and a small firmware patch that turns the mic into a USB microphone.

![The FX MIC panel](docs/fx-mic.jpg)

I bought the EP-2350 to dictate to coding agents. It turned out to be made for a speaker: its sound only leaves through an analog line out, so the Mac can't record from it. This is what I built to use it anyway, and then everything I found once I started reading its files.

## What it does

- **Push to talk.** Squeeze the handle and the Mac holds a key. The default is `fn`, which is hold-to-talk in Wispr Flow; the bottom button sends `return`. It works with any dictation app that listens for a key.
- **Every input is a key.** The handle, a shake and the three buttons can each be mapped to any key or combo. The panel shows the mic live while you press things.
- **USB microphone.** The firmware patch adds a 48 kHz mono audio input beside the mic's serial port and disk, so the Mac hears it over the USB-C cable. As on the mic itself, sound only flows while the handle is pushed.
- **Eight presets instead of four.** The mic holds four effect presets. A script on its own disk adds a second bank: tap the orange button for the next preset, hold it to flip banks. It runs at every power-on, without the Mac.
- **A sound editor in plain words.** Every effect and dial is explained, with twelve recipes (T-REX, MONSTER, CHIPMUNK, ROBOT, …), a processor-load meter, "try on mic" without saving, and a rough preview through the Mac.
- **Speaker.** Plays the mic's USB sound through the Mac's speakers.
- **Firmware tab.** Backs up the whole flash, installs the USB patch, puts the original back.

## What is not in this repo

teenage engineering's firmware. Nothing here contains it or anything built from it: no flash dumps, no UF2 files, no ROM images. The patch is source code plus a build script that works on **your own** backup of **your own** mic. `.gitignore` keeps those files out if you contribute.

## Install

You need a Mac (macOS 13 or later), the Xcode command line tools (`xcode-select --install`) and an EP-2350 on firmware 1.0.9.

```sh
git clone https://github.com/ljyjeffrey/fx-mic
cd fx-mic
./install.sh
```

`install.sh` links `app/` and `usbmic/` into `~/.local/share/fxmic/`, links the editor to `~/.local/bin/fxmic-config`, and builds `/Applications/FX MIC.app`. It never replaces something that already exists.

Open the app. It needs two permissions, which only you can grant: **Accessibility** (to type the keys) and **Microphone** (for SPEAKER).

Without the firmware patch you still get the keys, the presets, the banks and the editor. The Mac just can't record the mic over USB.

## The USB microphone patch

Read this part twice. A bad flash can leave the mic silent until you restore it.

1. Back up the mic's flash: USB MIC tab, **BACK UP**. The file lands in `~/.local/share/fxmic/firmware-backup/`.
2. Give the build script that backup under the name it expects, with its checksum beside it:

   ```sh
   cd ~/.local/share/fxmic/firmware-backup
   cp backup-<time>-<kind>.bin ep2350-1.0.9-flash-2MB.bin
   shasum -a 256 ep2350-1.0.9-flash-2MB.bin > ep2350-1.0.9-flash-2MB.bin.sha256
   ```

3. Build the patch, from the repo folder:

   ```sh
   python3 usbmic/build.py
   ```

   It checks the original bytes at every spot it changes and stops if anything differs, so it refuses other firmware versions and already-patched backups. It writes two files into `usbmic/`: the patched firmware and a restore file made from your backup.
4. Run `app/build.sh` again so the app knows the checksums of those two files, then press **INSTALL** on the USB MIC tab and follow the three steps.

**If the mic doesn't come back:** hold the handle, double-click the small button above the USB-C port, and keep holding. A boot drive appears (MICBOOT is in its name); copy `ep2350-1.0.9-ORIGINAL-restore.uf2` onto it. If it still doesn't come back, take a battery out and put it back in.

How the patch works, and every mistake on the way to it, is in [docs/firmware.md](docs/firmware.md).

## Status

Built and tested on one mic (firmware 1.0.9) and one Mac. Working on real hardware: push to talk, the USB microphone (clean 60-second sample-by-sample tests, real voice into Wispr Flow), the two preset banks at power-on, the sound editor, the speaker.

Not yet run end to end on real hardware when this was published: the app's own BACK UP, INSTALL and RESTORE buttons (the patch on my mic was flashed by hand with the same files), the "8 PRESETS" switch, the play-button sound switch, and the shake thresholds.

## Layout

| Folder | What is in it |
| --- | --- |
| `app/` | The menu bar app: Swift (`main.swift`, `Icon.swift`, `appicon.swift`), its page (`ui.html`), `build.sh`, the test hook `fxnote.swift`, and the bank figure in `hairline/`. |
| `bin/fxmic-config` | The preset editor and the local server the app talks to. Plain Python 3, no packages. Also runs by itself in Terminal. |
| `usbmic/` | The firmware patch (`usbmic.c`, `build.py`), a host test (`test_host.c`), tests that run against the real mic, and `inplace.py`, which updates the patch from the mic's own prompt. `history/` keeps versions 1 to 5, including the ones that crashed, for the record; they don't build from there. |
| `romfs/os.py` | The hook that starts the second preset bank at power-on. |
| `presets/` | The T-REX preset as JSON. |
| `legacy/` | The two small tools the app replaced: a push-to-talk agent and a monitor. |

## Credits

The bank figure runs on [Hairline](https://github.com/lucasmarkes/hairline) by Lucas Marques (MIT, licence in `app/hairline/`).

Not affiliated with or endorsed by teenage engineering. EP-2350 and the firmware it runs are theirs. Modifying your mic is at your own risk.

## Licence

[MIT](LICENSE), for everything in this repo.
