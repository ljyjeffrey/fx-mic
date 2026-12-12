// Hold the EP-2350 Mic FX handle = hold Fn (Wispr Flow push-to-talk). Release = release Fn.
// Bottom button (ui.sw(0), reads 0 while pressed) = Enter.
// The mic's USB serial port runs MicroPython; we start a tiny loop on it that prints H1/H0 (handle) and K1/K0 (bottom button) on change.
import Foundation
import CoreGraphics
import ApplicationServices

// Hysteresis: held above 50%, released below 20%, so a half-squeeze doesn't flicker.
let deviceLoop = "exec(\"import time\\np=0\\nq=0\\nwhile 1:\\n v=ui.handle()\\n h=1 if v>0.5 else (0 if v<0.2 else p)\\n if h!=p:\\n  print('H%d'%h); p=h\\n k=int(ui.sw(0)==0)\\n if k!=q:\\n  print('K%d'%k); q=k\\n time.sleep_ms(15)\")\r\n"

// Two banks of presets (written by fxmic-config as banks.py on the mic's disk) live only in the mic's RAM, so put them
// back each time the mic connects. Without banks.py this restores TE's own button handling. Must match fxmic-config.
let installBanks = "exec(\"try:\\n exec(open('banks.py').read())\\nexcept OSError:\\n ui.callback(python_callback)\")\r\n"

func log(_ s: String) { print("\(Date()) \(s)"); fflush(stdout) }

var fnDown = false
func setFn(_ down: Bool) {
    guard down != fnDown else { return }
    fnDown = down
    let ev = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 63, keyDown: down)!
    ev.type = .flagsChanged
    ev.flags = down ? .maskSecondaryFn : []
    ev.post(tap: .cghidEventTap)
    log(down ? "handle held -> Fn down" : "handle released -> Fn up")
}

var enterDown = false
func setEnter(_ down: Bool) {
    guard down != enterDown else { return }
    enterDown = down
    CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 36, keyDown: down)!.post(tap: .cghidEventTap)
    log(down ? "bottom button -> Enter down" : "bottom button -> Enter up")
}
func releaseAll() { setFn(false); setEnter(false) }

// Without Accessibility permission macOS silently drops the Fn events; this also adds us to the list in System Settings.
let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
log(trusted ? "accessibility: granted" : "accessibility: NOT granted, Fn presses will be ignored until you allow fxmic-ptt")

var fd: Int32 = -1
func send(_ s: String) { if fd >= 0 { _ = s.withCString { write(fd, $0, strlen($0)) } } }
// Never leave Fn stuck down, and stop the loop on the mic, when we quit.
for sig in [SIGINT, SIGTERM, SIGHUP] { signal(sig) { _ in releaseAll(); send("\u{03}"); exit(0) } }

func findPort() -> String? {
    (try? FileManager.default.contentsOfDirectory(atPath: "/dev"))?
        .first(where: { $0.hasPrefix("cu.usbmodemEP") }).map { "/dev/" + $0 }
}

var waiting = false
while true {  // wait for the mic, listen until it's unplugged, repeat
    guard let port = findPort(), case let f = open(port, O_RDWR | O_NOCTTY), f >= 0 else {
        if !waiting { log("waiting for Mic FX on USB-C..."); waiting = true }
        sleep(2); continue
    }
    fd = f; waiting = false
    var t = termios(); tcgetattr(fd, &t); cfmakeraw(&t); tcsetattr(fd, TCSANOW, &t)
    send("\u{03}\r\n")   // Ctrl-C: interrupt anything already running on the mic's prompt
    usleep(200_000)
    send(installBanks)
    usleep(500_000)
    send(deviceLoop)
    log("listening on \(port)")

    var line = [UInt8](), buf = [UInt8](repeating: 0, count: 256)
    while true {
        let n = read(fd, &buf, buf.count)
        if n <= 0 { break }
        for b in buf[0..<n] {
            if b == 10 || b == 13 {
                switch String(decoding: line, as: UTF8.self) {
                case "H1": setFn(true)
                case "H0": setFn(false)
                case "K1": setEnter(true)
                case "K0": setEnter(false)
                default: break
                }
                line.removeAll()
            } else { line.append(b) }
        }
    }
    log("mic disconnected"); releaseAll(); close(fd); fd = -1
}
