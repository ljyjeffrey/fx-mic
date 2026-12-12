// FX MIC: menu bar app for the Teenage Engineering EP-2350 Mic FX.
//  KEYS    the handle, the three buttons and a shake each press a key on the Mac (default: handle = fn, play button = return, for Wispr Flow)
//  SPEAKER plays the mic's USB sound through the Mac's output
//  SOUNDS  the fxmic-config preset editor, inside the flyout
//  BANKS   8 presets instead of 4 (switch + guide)
//  USB MIC installs / removes the firmware patch that makes the mic a USB microphone, and backs the flash up
// The flyout is a transparent panel holding a web view (ui.html); the page draws the whole device.
import AppKit
import WebKit
import AVFoundation
import CoreAudio
import CryptoKit
import ServiceManagement

let home = FileManager.default.homeDirectoryForCurrentUser.path
let dataDir = home + "/.local/share/fxmic/"
let pidFile = dataDir + "app.pid"
let editorScript = home + "/.local/bin/fxmic-config"
let editorURL = URL(string: "http://127.0.0.1:8765/")!
let testMode = ProcessInfo.processInfo.environment["FXMIC_TEST"] == "1"
let D = UserDefaults.standard
let inputs = ["handle", "play", "select", "fx", "shake"]
D.register(defaults: ["ptt": true, "speaker": false, "sfx": true,
                      "handleKey": 63, "handleLabel": "fn", "playKey": 36, "playLabel": "return",
                      "selectKey": -1, "selectLabel": "", "fxKey": -1, "fxLabel": "", "shakeKey": -1, "shakeLabel": ""])

func log(_ s: String) { FileHandle.standardError.write("\(Date()) \(s)\n".data(using: .utf8)!) }

// MARK: keys
let modFlags: [Int: UInt64] = [63: 0x800000, 56: 0x20000, 60: 0x20000, 59: 0x40000, 62: 0x40000, 58: 0x80000, 61: 0x80000, 55: 0x100000, 54: 0x100000]
let modSymbols: [(UInt64, String)] = [(0x800000, "fn "), (0x40000, "⌃"), (0x80000, "⌥"), (0x20000, "⇧"), (0x100000, "⌘")]
let keyNames: [Int: String] = [63: "fn", 36: "return", 76: "enter", 49: "space", 48: "tab", 53: "esc", 51: "delete", 117: "del",
    56: "shift", 60: "shift", 59: "ctrl", 62: "ctrl", 58: "option", 61: "option", 55: "cmd", 54: "cmd",
    123: "←", 124: "→", 125: "↓", 126: "↑", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
    101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19"]
func post(_ code: Int, _ mods: UInt64, _ down: Bool) {
    guard code >= 0, let ev = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: CGKeyCode(code), keyDown: down) else { return }
    if let f = modFlags[code] { ev.type = .flagsChanged; ev.flags = down ? CGEventFlags(rawValue: f | mods) : [] }   // a modifier alone, or several together
    else if mods != 0 { ev.flags = CGEventFlags(rawValue: mods) }
    ev.post(tap: .cghidEventTap)
}
var held: [String: (Int, UInt64)] = [:]   // input -> the key that went down, so a release always matches its press
var keysBlocked = false                   // during a firmware install the handle must be held: don't type with it
func setKey(_ which: String, _ down: Bool) {
    if down {
        guard D.bool(forKey: "ptt"), !keysBlocked, held[which] == nil else { return }
        let code = D.integer(forKey: which + "Key"); guard code >= 0 else { return }
        let k = (code, UInt64(D.integer(forKey: which + "Mods")))
        held[which] = k; post(k.0, k.1, true)
    } else if let k = held.removeValue(forKey: which) { post(k.0, k.1, false) }
}
func releaseAll() { for i in inputs { setKey(i, false) } }

// MARK: the mic's serial prompt
// A small loop on the mic's MicroPython prompt prints a line whenever something changes:
// H1/H0 handle past 50% / under 20%, A B C + 1/0 the play / sample-select / effect-select buttons (ui.sw(0..2), 0 = pressed),
// V<0-24> handle position, Q<0-12> shake level, S1/S0 shake over 50% / under 25%, P<bank>,<effect slot>,<sample slot>.
// It has to stay under ~700 characters: the prompt drops longer lines.
let loopSource = """
import time
p=0;lv=-1;ls=-1;sh=0;lf=0;b=[0,0,0]
while 1:
 v=ui.handle()
 h=1 if v>0.5 else(0 if v<0.2 else p)
 if h!=p:print('H%d'%h);p=h
 for i in range(3):
  k=int(ui.sw(i)==0)
  if k!=b[i]:print('ABC'[i]+str(k));b[i]=k
 n=int(v*24)
 if n!=lv:print('V%d'%n);lv=n
 s=ui.shaker()
 q=int(max(0,min(s,1))*12)
 if q!=ls:print('Q%d'%q);ls=q
 t=1 if s>0.5 else(0 if s<0.25 else sh)
 if t!=sh:print('S%d'%t);sh=t
 f=(globals().get('bank',0),fx_pos,sam_pos)
 if f!=lf:print('P%d,%d,%d'%f);lf=f
 time.sleep_ms(15)
"""
let deviceLoop = "exec(\"" + loopSource.replacingOccurrences(of: "\n", with: "\\n") + "\")\r\n"
// Preset banks live in the mic's RAM; put them back on every connect. Must match BANKS_INSTALL in fxmic-config.
let installBanks = "exec(\"try:\\n exec(open('banks.py').read())\\nexcept OSError:\\n ui.callback(python_callback)\")\r\n"
// Button sound off: wrap the mic's button handler so "sample down" (0x10000) / "sample up" (0x20000) never reach it.
let muteSample = "exec(\"_h=bank_cb if 'bank_cb' in globals() else python_callback\\ndef _w(m):\\n if m!=65536 and m!=131072:\\n  _h(m)\\nui.callback(_w)\")\r\n"
// firmware version, and whether the USB microphone patch is running (its flag word in RAM reads 'USB5')
let askFirmware = "import uctypes,test\r\nprint('F%d.%d.%d'%tuple(test.version()[:3]),uctypes.bytes_at(0x2007ef5c,4)==b'5BSU')\r\n"

final class MicLink {
    var paused = false      // the preset editor is using the prompt (SIGUSR1/SIGUSR2 from fxmic-config)
    var restart = false     // a setting changed: run the connect sequence again
    var job: ((MicLink) -> Void)?   // runs once on this thread with the prompt idle (the flash backup)
    var onLine: (String) -> Void = { _ in }
    var onConnect: (Bool) -> Void = { _ in }
    private(set) var port = ""
    private var fd: Int32 = -1, dead = false, acc = [UInt8](), queue = [String](), buf = [UInt8](repeating: 0, count: 4096)
    func send(_ s: String) { if fd >= 0 { _ = s.withCString { write(fd, $0, strlen($0)) } } }
    func stopLoop() { send("\u{03}") }   // on quit: leave the mic's prompt idle
    /// The next line the mic printed, or nil after `ms` with nothing (or when the port went away: `dead`).
    func readLine(_ ms: Int32) -> String? {
        while queue.isEmpty {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&p, 1, ms)
            if r < 0 { dead = true; return nil }
            if r == 0 { return nil }
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EAGAIN { continue }
            if n <= 0 { dead = true; return nil }
            for b in buf[0..<n] {
                if b == 10 || b == 13 { if !acc.isEmpty { queue.append(String(decoding: acc, as: UTF8.self)); acc.removeAll(keepingCapacity: true) } }
                else if acc.count < 1200 { acc.append(b) }
            }
        }
        return queue.removeFirst()
    }
    func run() {
        while true {
            guard !paused, let name = (try? FileManager.default.contentsOfDirectory(atPath: "/dev"))?.first(where: { $0.hasPrefix("cu.usbmodemEP") }),
                  case let f = open("/dev/" + name, O_RDWR | O_NOCTTY | O_NONBLOCK), f >= 0 else { usleep(500_000); continue }
            fd = f; port = name; restart = false; dead = false; acc.removeAll(); queue.removeAll()
            var t = termios(); tcgetattr(fd, &t); cfmakeraw(&t); tcsetattr(fd, TCSANOW, &t)
            send("\u{03}\r\n"); usleep(200_000)
            if let j = job { job = nil; j(self); send("\u{03}"); usleep(100_000); close(fd); fd = -1; continue }
            send(installBanks); usleep(500_000)
            if !D.bool(forKey: "sfx") { send(muteSample); usleep(150_000) }
            send(askFirmware); usleep(100_000)
            send(deviceLoop)
            log("listening on \(name)")
            DispatchQueue.main.async { self.onConnect(true) }
            while !paused && !restart && !dead && job == nil {
                if let s = readLine(200) { DispatchQueue.main.async { self.onLine(s) } }
            }
            if !dead { send("\u{03}"); usleep(120_000) }
            close(fd); fd = -1
            log(paused ? "paused for the editor" : dead ? "mic disconnected" : "restarting")
            DispatchQueue.main.async { self.onConnect(false) }
        }
    }
    /// Read the mic's whole 2 MB flash over the prompt (read-only). Call from `job`.
    func readFlash(_ progress: @escaping (Double) -> Void) -> Data? {
        let total = 2 * 1024 * 1024
        send("import uctypes,binascii\r\n"); usleep(100_000)
        send("for i in range(0,\(total),512):print('M',binascii.hexlify(uctypes.bytearray_at(0x10000000+i,512)).decode())\r\n\r\n")
        var data = Data(capacity: total)
        while data.count < total {
            guard let s = readLine(5000) else { return nil }
            guard s.hasPrefix("M "), s.utf8.count == 1026 else { continue }
            var bytes = [UInt8](); bytes.reserveCapacity(512)
            var hi: UInt8 = 0, odd = false
            for c in s.utf8.dropFirst(2) {
                let v: UInt8 = c >= 97 ? c - 87 : c - 48
                if odd { bytes.append(hi << 4 | v) } else { hi = v }
                odd.toggle()
            }
            data.append(contentsOf: bytes)
            if data.count % 65536 == 0 { let p = Double(data.count) / Double(total); DispatchQueue.main.async { progress(p) } }
        }
        return data
    }
}

// MARK: Mac as speaker
// AVAudioEngine on macOS shares one device between input and output, so the mic is read with a HAL callback
// into a ring and a source node plays the ring on the default output.
// shortcut: no drift correction between the mic's clock and the Mac's; the ring re-centres (one click)
// when it runs empty or over. Upgrade to an aggregate device if that is ever audible.
final class Speaker {
    private var dev: AudioDeviceID = 0, procID: AudioDeviceIOProcID?, engine: AVAudioEngine?
    private let ring = UnsafeMutablePointer<Float>.allocate(capacity: 16384)
    private let st = UnsafeMutablePointer<Int>.allocate(capacity: 5)   // written, read, primed, re-centres, output calls
    private var seenW = 0, seenC = 0, stale = 0
    let pk = UnsafeMutablePointer<Float>.allocate(capacity: 1)         // loudest sample since last read
    init() { pk.initialize(to: 0) }
    var running: Bool { engine != nil }
    private func prop<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ v: inout T) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var n = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == 0
    }
    private func findMic() -> AudioDeviceID {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
        for id in ids {
            var name: Unmanaged<CFString>?
            if prop(id, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &name), let s = name?.takeRetainedValue() as String?, s.contains("EP_2350") { return id }
        }
        return 0
    }
    var micPresent: Bool { findMic() != 0 }
    var alive: Bool { var v: UInt32 = 0; return dev != 0 && prop(dev, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal, &v) && v != 0 }
    @discardableResult func start() -> Bool {
        guard engine == nil else { return true }
        dev = findMic(); guard dev != 0 else { return false }
        var f = AudioStreamBasicDescription()
        guard prop(dev, kAudioDevicePropertyStreamFormat, kAudioObjectPropertyScopeInput, &f), f.mFormatFlags & kAudioFormatFlagIsFloat != 0, f.mSampleRate > 0 else { return false }
        let ch = Int(max(f.mChannelsPerFrame, 1)), N = 16384, TARGET = 2048
        let ring = self.ring, st = self.st, pk = self.pk
        ring.initialize(repeating: 0, count: N); st.initialize(repeating: 0, count: 5); seenW = 0; seenC = 0; stale = 0
        guard AudioDeviceCreateIOProcIDWithBlock(&procID, dev, nil, { _, inData, _, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            guard let b = abl.first, let p = b.mData else { return }
            let frames = Int(b.mDataByteSize) / (4 * ch); let x = p.bindMemory(to: Float32.self, capacity: frames * ch)
            var w = st[0]
            for i in 0..<frames { let v = x[i * ch]; ring[w % N] = v; w += 1; if abs(v) > pk.pointee { pk.pointee = abs(v) } }
            st[0] = w
        }) == 0, let pid = procID, AudioDeviceStart(dev, pid) == 0 else { procID = nil; return false }
        let e = AVAudioEngine()
        let fmt = AVAudioFormat(standardFormatWithSampleRate: f.mSampleRate, channels: 1)!
        let src = AVAudioSourceNode(format: fmt) { _, _, count, abl in
            let o = UnsafeMutableAudioBufferListPointer(abl)[0].mData!.bindMemory(to: Float32.self, capacity: Int(count))
            let n = Int(count), w = st[0]; var r = st[1]; st[4] += 1
            if st[2] == 0 {                                               // filling: wait for TARGET samples, then start there
                if w - r < TARGET + n { for i in 0..<n { o[i] = 0 }; return noErr }
                r = w - TARGET - n; st[2] = 1
            } else if w - r < n {                                         // ran empty: play silence and refill
                st[2] = 0; st[3] += 1; for i in 0..<n { o[i] = 0 }; return noErr
            } else if w - r > N - 1024 { r = w - TARGET - n; st[3] += 1 } // about to overrun: skip ahead
            for i in 0..<n { o[i] = ring[(r + i) % N] }
            st[1] = r + n
            return noErr
        }
        e.attach(src); e.connect(src, to: e.mainMixerNode, format: fmt)
        do { try e.start() } catch { log("speaker: \(error.localizedDescription)"); AudioDeviceStop(dev, pid); AudioDeviceDestroyIOProcID(dev, pid); procID = nil; return false }
        engine = e; log("speaker on"); return true
    }
    /// Call once a second while running. After 3 bad seconds in a row it says why sound is not flowing:
    /// the Mac stops the output by itself when its sound devices change, and then nothing restarts it.
    func stalled() -> String? {
        guard let e = engine else { return nil }
        let w = st[0], c = st[4]
        let why = !e.isRunning ? "the Mac's output stopped" : w == seenW ? "no sound arriving from the mic" : c == seenC ? "the Mac's output is not asking for sound" : nil
        seenW = w; seenC = c; stale = why == nil ? 0 : stale + 1
        return stale >= 3 ? why : nil
    }
    func stop() {
        guard let e = engine else { return }
        e.stop(); engine = nil
        if let pid = procID { AudioDeviceStop(dev, pid); AudioDeviceDestroyIOProcID(dev, pid); procID = nil }
        pk.pointee = 0; log("speaker off")
    }
}

// MARK: firmware files
// Both images are for TE firmware 1.0.9 only and write flash 0x000000-0x0C0FFF (presets, samples and banks are not touched).
// Their SHA-256 (Hashes.swift, written by build.sh from the files that were verified on the mic) is checked before every copy.
let fwDir = dataDir + "usbmic/"
let uf2Path = ["install": fwDir + "ep2350-1.0.9-usbmic.uf2", "restore": fwDir + "ep2350-1.0.9-ORIGINAL-restore.uf2"]
let backupDir = dataDir + "firmware-backup/"
func sha256(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

// MARK: the flyout
final class Panel: NSPanel { override var canBecomeKey: Bool { true } }

final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 720), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    var web: WKWebView!
    var editorWin: NSWindow?
    let link = MicLink(), speaker = Speaker()
    var server: Process?
    var connected = false, trusted = false, uiReady = false, lastLive = ""
    var recording: String?, recMods: UInt64 = 0, recLast = -1
    var handle = 0, shake = 0, bank = 0, pos = -1, sam = 0
    var version = "", usb = false                                   // from the mic's F line
    var fwJob = "", fwStage = "", fwMsg = "", fwProgress = 0.0, fwDeadline = Date.distantFuture, fwFake = false
    var sources: [DispatchSourceSignal] = [], serverCheck = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.fxmic.app").count > 1 { NSApp.terminate(nil); return }
        try? "\(getpid())".write(toFile: pidFile, atomically: true, encoding: .utf8)
        startServer()

        let b = item.button!
        b.image = micIcon(squeezed: false)
        b.target = self; b.action = #selector(toggle); b.appearsDisabled = true

        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(self, name: "fx")
        web = WKWebView(frame: panel.contentLayoutRect, configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        web.uiDelegate = self; web.navigationDelegate = self; web.autoresizingMask = [.width, .height]
        panel.contentView = web
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = .statusBar; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        loadUI()

        link.onLine = { [unowned self] s in self.line(s) }
        link.onConnect = { [unowned self] on in
            self.connected = on
            if !on { releaseAll(); self.handle = 0; self.shake = 0; self.js("fx.held(null)"); self.item.button?.image = micIcon(squeezed: false) }
            self.item.button?.appearsDisabled = !on; self.pushState()
        }
        Thread.detachNewThread { [link] in link.run() }

        // the preset editor asks for the mic's prompt with SIGUSR1 and gives it back with SIGUSR2
        for (sig, pause) in [(SIGUSR1, true), (SIGUSR2, false)] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main); s.setEventHandler { [unowned self] in self.link.paused = pause; self.pushState() }; s.resume(); sources.append(s)
        }
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main); s.setEventHandler { NSApp.terminate(nil) }; s.resume(); sources.append(s)
        }

        trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): !testMode] as CFDictionary)
        if #available(macOS 13.0, *), !D.bool(forKey: "loginSet") {   // takes over from the old fxmic-ptt login agent; the LOGIN switch turns it off
            D.set(true, forKey: "loginSet"); try? SMAppService.mainApp.register()
        }
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [unowned self] _ in self.tick() }
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [unowned self] _ in self.live() }

        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [unowned self] _ in if self.fwJob.isEmpty { self.hide() } }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [unowned self] e in self.key(e) }
        if testMode { testHooks() }
    }
    func applicationWillTerminate(_ n: Notification) {
        releaseAll(); link.stopLoop(); speaker.stop(); server?.terminate()
        try? FileManager.default.removeItem(atPath: pidFile)
    }

    // the panel only ever shows the app's own page (loaded as a string): if its main frame is sent anywhere else, put the page back
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if w === web, a.targetFrame?.isMainFrame == true, a.navigationType != .other || a.request.url?.query != nil {
            log("the panel was sent to \(a.request.url?.absoluteString ?? "?"); putting its page back")
            decisionHandler(.cancel); DispatchQueue.main.async { self.loadUI() }; return
        }
        decisionHandler(.allow)
    }
    func loadUI() {   // in test mode straight from the source folder, so `fxnote reload x` shows an edit
        let u = testMode ? URL(fileURLWithPath: dataDir + "app/ui.html") : Bundle.main.url(forResource: "ui", withExtension: "html")
        guard let u = u, let html = try? String(contentsOf: u, encoding: .utf8) else { return }
        uiReady = false
        web.loadHTMLString(html, baseURL: editorURL)   // same origin as the editor, so the page can embed it and read its state
    }
    // the editor's local server; if one is already running (fxmic-config in a terminal) ours exits and that one is used
    func startServer() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = [editorScript]
        var env = ProcessInfo.processInfo.environment; env["FXMIC_NO_BROWSER"] = "1"; p.environment = env
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run(); server = p } catch { log("editor: \(error.localizedDescription)") }
    }

    // MARK: events from the mic
    func line(_ s: String) {
        let map = ["H": "handle", "A": "play", "B": "select", "C": "fx"]
        if s.count == 2, let which = map[String(s.prefix(1))], let on = Int(s.suffix(1)) {
            setKey(which, on == 1); js("fx.held('\(which)',\(on))")
            if which == "handle" { item.button?.image = micIcon(squeezed: on == 1) }   // the menu bar mic squeezes with the real one
        } else if s == "S1" || s == "S0" {
            if s == "S1" { setKey("shake", true); DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { setKey("shake", false) } }   // a shake is a tap
            js("fx.held('shake',\(s.suffix(1)))")
        } else if s.hasPrefix("V"), let v = Int(s.dropFirst()) { handle = v }
        else if s.hasPrefix("Q"), let v = Int(s.dropFirst()) { shake = v }
        else if s.hasPrefix("P") {
            let a = s.dropFirst().split(separator: ",").compactMap { Int($0) }
            if a.count == 3 { bank = a[0]; pos = a[1]; sam = a[2]; pushState() }
        } else if s.hasPrefix("F"), s.hasSuffix("True") || s.hasSuffix("False"), let v = s.dropFirst().split(separator: " ").first {
            version = String(v); usb = s.hasSuffix("True")
            if fwStage == "reboot" { fwVerdict() }
            pushState()
        }
    }
    func tick() {
        let t = AXIsProcessTrusted(); if t != trusted { trusted = t; pushState() }
        let want = D.bool(forKey: "speaker")
        if speaker.running, let why = speaker.stalled() { log("speaker stalled: \(why); restarting"); speaker.stop() }
        if speaker.running && (!want || !speaker.alive) { speaker.stop(); pushState() }
        else if want && !speaker.running && speaker.micPresent {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: if speaker.start() { pushState() }
            case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { _ in }
            default: break
            }
        }
        fwTick()
        serverCheck += 1
        if serverCheck % 10 == 0, !(server?.isRunning ?? false) { startServer() }   // e.g. its port was taken at launch
    }
    func live() {
        guard panel.isVisible, uiReady else { return }
        let p = speaker.pk.pointee; speaker.pk.pointee = 0
        let s = "fx.live(\(handle),\(shake),\(speaker.running ? String(format: "%.4f", p) : "-1"))"
        if s != lastLive { lastLive = s; web.evaluateJavaScript(s) }
    }

    // MARK: firmware: install / restore through the mic's update mode, and backup
    func fwSet(_ job: String, _ stage: String, _ msg: String = "") { fwJob = job; fwStage = stage; fwMsg = msg; keysBlocked = !job.isEmpty && stage != "done" && stage != "fail"; if keysBlocked { releaseAll() }; pushState() }
    func fwStart(_ job: String, fake: Bool = false) {
        guard fwJob.isEmpty || fwStage == "done" || fwStage == "fail" else { return }
        fwFake = fake
        if job == "backup" {
            guard connected else { return fwSet(job, "fail", "The mic isn't connected.") }
            fwProgress = 0; fwSet(job, "read")
            link.job = { [unowned self] l in
                let d = l.readFlash { p in self.fwProgress = p; self.pushState() }
                DispatchQueue.main.async { self.backupDone(d) }
            }
            return
        }
        guard let path = uf2Path[job], let d = FileManager.default.contents(atPath: path) else { return fwSet(job, "fail", "The firmware file is missing.") }
        guard sha256(d) == uf2SHA[job] else { return fwSet(job, "fail", "The firmware file has changed since it was verified. Not installing it.") }
        if !fake {
            guard version == "1.0.9" else { return fwSet(job, "fail", version.isEmpty ? "Connect the mic first, so its firmware version can be read." : "This is made for firmware 1.0.9 only. The mic has \(version).") }
            guard usb != (job == "install") else { return fwSet(job, "fail", job == "install" ? "Already installed." : "The mic already has the original firmware.") }
        }
        fwSet(job, "guide")
    }
    func bootVolume() -> URL? {
        for u in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? [] {
            let name = u.lastPathComponent.uppercased().filter { $0.isLetter }
            if name.contains("MICBOOT"), FileManager.default.fileExists(atPath: u.appendingPathComponent("INFO_UF2.TXT").path) { return u }
        }
        return nil
    }
    func fwTick() {
        if fwStage == "guide", let vol = bootVolume(), let src = uf2Path[fwJob] {
            fwSet(fwJob, "copy")
            DispatchQueue.global().async {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/cp"); p.arguments = ["-X", src, vol.appendingPathComponent("FXMIC.UF2").path]
                p.standardError = FileHandle.nullDevice
                try? p.run(); p.waitUntilExit()   // usually ends with an error: the mic restarts the moment the last block lands
                DispatchQueue.main.async {
                    log("uf2 copy ended with status \(p.terminationStatus)")
                    self.fwDeadline = Date().addingTimeInterval(60); self.fwSet(self.fwJob, "reboot")
                    if self.fwFake { self.link.restart = true }
                }
            }
        } else if fwStage == "reboot", Date() > fwDeadline {
            fwSet(fwJob, "fail", "The mic didn't come back. Take one battery out, put it back, squeeze the handle. If it still isn't there: hold the handle, double-click the small button and press RESTORE.")
        }
    }
    func fwVerdict() {
        let ok = usb == (fwJob == "install")
        fwSet(fwJob, ok ? "done" : "fail", ok ? (fwJob == "install" ? "USB microphone installed. You can let go of the handle." : "Original firmware is back. You can let go of the handle.")
                                             : "The mic restarted, but it still has the \(usb ? "USB microphone" : "original") firmware. Try again.")
    }
    func backupDone(_ d: Data?) {
        guard let d = d else { return fwSet("backup", "fail", "The read stopped part-way. Nothing was saved.") }
        let kind = fwSHA.first { $0.value == sha256(d.prefix(0xC1000)) }?.key ?? "unknown"
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let name = "backup-\(f.string(from: Date()))-\(kind).bin"
        do {
            try FileManager.default.createDirectory(atPath: backupDir, withIntermediateDirectories: true)
            try d.write(to: URL(fileURLWithPath: backupDir + name))
        } catch { return fwSet("backup", "fail", "Couldn't save the backup: \(error.localizedDescription)") }
        let what = ["original": "TE's original 1.0.9", "usbmic": "1.0.9 with the USB microphone"][kind] ?? "a firmware this app doesn't know"
        fwSet("backup", "done", "Saved all 2 MB of the mic's memory as \(name). The firmware part is byte-for-byte \(what).")
    }
    var lastBackup: String {
        ((try? FileManager.default.contentsOfDirectory(atPath: backupDir)) ?? []).filter { $0.hasPrefix("backup-") }.sorted().last ?? ""
    }

    // MARK: page <-> app
    func js(_ s: String) { if uiReady { web.evaluateJavaScript(s) } }
    func pushState() {
        var login = false
        if #available(macOS 13.0, *) { login = SMAppService.mainApp.status == .enabled }
        var map: [String: String] = [:]
        for i in inputs { map[i] = D.integer(forKey: i + "Key") >= 0 ? (D.string(forKey: i + "Label") ?? "") : "" }
        let st: [String: Any] = ["connected": connected, "busy": link.paused, "ptt": D.bool(forKey: "ptt"), "speaker": D.bool(forKey: "speaker"),
            "sfx": D.bool(forKey: "sfx"), "map": map, "recording": recording ?? "", "trusted": trusted, "login": login,
            "bank": bank, "pos": pos, "sam": sam, "speakerOn": speaker.running, "micAllowed": AVCaptureDevice.authorizationStatus(for: .audio) != .denied,
            "serial": link.port.replacingOccurrences(of: "cu.usbmodem", with: ""), "version": version, "usb": usb, "input": speaker.micPresent,
            "original": FileManager.default.fileExists(atPath: uf2Path["restore"]!), "lastBackup": lastBackup,
            "fw": ["job": fwJob, "stage": fwStage, "msg": fwMsg, "progress": fwProgress]]
        if let d = try? JSONSerialization.data(withJSONObject: st), let s = String(data: d, encoding: .utf8) { js("fx.state(\(s))") }
    }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let cmd = d["cmd"] as? String else { return }
        switch cmd {
        case "ready":
            uiReady = true; lastLive = ""; pushState()
        case "size": if let h = d["h"] as? Double, h > 200 { var f = panel.frame; let top = f.maxY; f.size.height = CGFloat(h); f.origin.y = top - f.size.height; panel.setFrame(f, display: true) }
        case "set":
            guard let k = d["key"] as? String, ["ptt", "speaker", "sfx"].contains(k), let v = d["value"] as? Bool else { return }
            D.set(v, forKey: k)
            if k == "ptt" && !v { releaseAll() }
            if k == "sfx" { link.restart = true }          // the mic's button handler is swapped on (re)connect
            if k == "speaker" { tick() }
            pushState()
        case "record": if let w = d["which"] as? String, inputs.contains(w) { recording = w; recMods = 0; recLast = -1; pushState() }
        case "clear": if let w = d["which"] as? String, inputs.contains(w) { mapKey(w, -1, 0, "") }
        case "cancel": recording = nil; pushState()
        case "wispr":
            for i in inputs { mapKey(i, -1, 0, "") }
            mapKey("handle", 63, 0, "fn"); mapKey("play", 36, 0, "return")
        case "login":
            if #available(macOS 13.0, *), let v = d["value"] as? Bool { do { if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { log("login item: \(error.localizedDescription)") } }
            pushState()
        case "ax": NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        case "micperm": NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        case "fw": if let j = d["job"] as? String, ["install", "restore", "backup"].contains(j) { fwStart(j) }
        case "fwclose": if fwStage != "copy" && fwStage != "read" { fwSet("", "") }
        case "reveal": NSWorkspace.shared.open(URL(fileURLWithPath: backupDir))
        case "pop": openEditor()
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }
    func mapKey(_ which: String, _ code: Int, _ mods: UInt64, _ label: String) {
        setKey(which, false)
        D.set(code, forKey: which + "Key"); D.set(Int(mods), forKey: which + "Mods"); D.set(label, forKey: which + "Label")
        recording = nil; pushState()
    }
    // Recording a key: a plain key (with whatever modifiers are down), or modifiers alone (taken when the first one is let go).
    func key(_ e: NSEvent) -> NSEvent? {
        guard panel.isKeyWindow else { return e }
        let code = Int(e.keyCode)
        guard let which = recording else {
            if e.type == .keyDown && code == 53 && fwJob.isEmpty { hide(); return nil }
            return e
        }
        if e.type == .flagsChanged {
            guard let f = modFlags[code] else { return e }
            if UInt64(e.modifierFlags.rawValue) & f != 0 { recMods |= f; recLast = code; return nil }
            guard recLast >= 0, let own = modFlags[recLast] else { return e }
            let others = recMods & ~own
            mapKey(which, recLast, others, modSymbols.filter { others & $0.0 != 0 }.map { $0.1 }.joined() + (keyNames[recLast] ?? ""))
            return nil
        }
        let mods = UInt64(e.modifierFlags.rawValue) & 0x1E0000
        if mods == 0 && code == 53 { recording = nil; pushState(); return nil }   // esc cancels
        if mods == 0 && code == 51 { mapKey(which, -1, 0, ""); return nil }       // delete = no key
        mapKey(which, code, mods, modSymbols.filter { mods & $0.0 != 0 }.map { $0.1 }.joined() + (keyNames[code] ?? e.charactersIgnoringModifiers?.uppercased() ?? "key \(code)"))
        return nil
    }

    // MARK: showing the flyout
    @objc func toggle() { panel.isVisible ? hide() : show() }
    func show() {
        guard let b = item.button, let bw = b.window else { return }
        let br = bw.convertToScreen(b.convert(b.bounds, to: nil))
        let scr = bw.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
        let w = panel.frame.width, h = panel.frame.height
        let x = max(scr.minX + 4, min(br.midX - w / 2, scr.maxX - w - 4))
        panel.setFrame(NSRect(x: x, y: br.minY - h, width: w, height: h), display: true)
        panel.makeKeyAndOrderFront(nil)
        js("fx.open(\(Int(br.midX - x)))"); pushState()
    }
    func hide() { guard panel.isVisible else { return }; recording = nil; panel.orderOut(nil); js("fx.closed()") }
    func openEditor() {
        hide()
        if editorWin == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 820), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "FX MIC · sound lab"; w.isReleasedWhenClosed = false; w.center()
            let v = WKWebView(frame: w.contentLayoutRect); v.uiDelegate = self; v.autoresizingMask = [.width, .height]
            w.contentView = v; v.load(URLRequest(url: editorURL)); editorWin = w
        }
        NSApp.activate(ignoringOtherApps: true); editorWin?.makeKeyAndOrderFront(nil)
    }

    // MARK: web view chores (the editor uses confirm(), and its preview records from the Mac's own microphone)
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame f: WKFrameInfo, completionHandler done: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true); done(a.runModal() == .alertFirstButtonReturn)
    }
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame f: WKFrameInfo, completionHandler done: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = message; NSApp.activate(ignoringOtherApps: true); a.runModal(); done()
    }
    @available(macOS 12.0, *)
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(origin.host == "127.0.0.1" ? .grant : .deny)
    }

    // MARK: test hooks (only with FXMIC_TEST=1): fxnote js <code> | eval <file> <code> | snap <png> | line <mic line> | fw <job>
    func testHooks() {
        let dn = DistributedNotificationCenter.default()
        func on(_ name: String, _ f: @escaping (String) -> Void) {
            dn.addObserver(forName: .init("local.fxmic.app." + name), object: nil, queue: .main) { n in if let s = n.object as? String { f(s) } }
        }
        on("js") { [unowned self] s in self.js(s) }
        on("reload") { [unowned self] _ in self.loadUI(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.js("fx.open(220)"); self.pushState() } }
        on("line") { [unowned self] s in self.line(s) }
        on("fw") { [unowned self] s in self.fwStart(s, fake: true) }
        on("eval") { [unowned self] s in
            guard let i = s.firstIndex(of: "\n") else { return }
            self.web.evaluateJavaScript(String(s[s.index(after: i)...])) { r, e in try? "\(r ?? e ?? "nil")".write(toFile: String(s[..<i]), atomically: true, encoding: .utf8) }
        }
        on("snap") { [unowned self] path in
            if !self.panel.isVisible { self.show() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                self.web.takeSnapshot(with: nil) { img, _ in
                    guard let t = img?.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) else { return }
                    try? png.write(to: URL(fileURLWithPath: path))
                }
            }
        }
    }
}

freopen(home + "/Library/Logs/fxmic-app.log", "a", stderr)
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
