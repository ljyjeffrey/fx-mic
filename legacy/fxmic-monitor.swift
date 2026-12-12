// fxmic-monitor [seconds]: play the Mic FX's USB sound through the Mac's current output until Ctrl-C
// (or for [seconds]). Shows a level meter; "--" means the mic is sending silence (handle not pushed).
import AVFoundation
import CoreAudio

var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
var size: UInt32 = 0
AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
var dev: AudioDeviceID = 0
for id in ids {
    var name: Unmanaged<CFString>?
    var n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var na = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    if AudioObjectGetPropertyData(id, &na, 0, nil, &n, &name) == 0, let s = name?.takeRetainedValue() as String?, s.contains("EP_2350") { dev = id }
}
guard dev != 0 else { print("Mic FX not found: plug it in over USB-C and push the handle to turn it on."); exit(1) }

// AVAudioEngine on macOS shares one device between its input and output, so the mic is read with a HAL
// callback into a ring and a source node plays the ring on the default output.
// shortcut: no drift correction between the mic's clock and the Mac's; the ring re-centres (one click)
// when it runs empty or over, maybe once in many minutes. Upgrade to an aggregate device if that is audible.
let N = 16384, TARGET = 2048
let ring = UnsafeMutablePointer<Float>.allocate(capacity: N); ring.initialize(repeating: 0, count: N)
let st = UnsafeMutablePointer<Int>.allocate(capacity: 4); st.initialize(repeating: 0, count: 4)   // written, read, primed, re-centres
let pk = UnsafeMutablePointer<Float>.allocate(capacity: 1); pk.initialize(to: 0)
var f = AudioStreamBasicDescription(); var fn = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
var fa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamFormat, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
AudioObjectGetPropertyData(dev, &fa, 0, nil, &fn, &f)
guard f.mFormatFlags & kAudioFormatFlagIsFloat != 0, f.mSampleRate > 0 else { print("unexpected mic format"); exit(1) }
let ch = Int(max(f.mChannelsPerFrame, 1))
var procID: AudioDeviceIOProcID?
guard AudioDeviceCreateIOProcIDWithBlock(&procID, dev, nil, { _, inData, _, _, _ in
    let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
    guard let b = abl.first, let p = b.mData else { return }
    let frames = Int(b.mDataByteSize) / (4 * ch); let x = p.bindMemory(to: Float32.self, capacity: frames * ch)
    var w = st[0]
    for i in 0..<frames { let v = x[i * ch]; ring[w % N] = v; w += 1; if abs(v) > pk.pointee { pk.pointee = abs(v) } }
    st[0] = w
}) == 0, let pid = procID, AudioDeviceStart(dev, pid) == 0 else { print("can't open the mic"); exit(1) }

let engine = AVAudioEngine()
let fmt = AVAudioFormat(standardFormatWithSampleRate: f.mSampleRate, channels: 1)!
let src = AVAudioSourceNode(format: fmt) { _, _, count, abl in
    let o = UnsafeMutableAudioBufferListPointer(abl)[0].mData!.bindMemory(to: Float32.self, capacity: Int(count))
    let n = Int(count), w = st[0]; var r = st[1]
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
engine.attach(src); engine.connect(src, to: engine.mainMixerNode, format: fmt)
do { try engine.start() } catch { print("can't start audio:", error.localizedDescription); exit(1) }
print("Mic FX -> Mac speakers. Push the handle and talk. Ctrl-C to stop. Keep the volume low: the mic hears the speakers.")
let stopAt = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]).map { Date().addingTimeInterval($0) } : nil
var heard: Float = 0
while stopAt == nil || Date() < stopAt! {
    Thread.sleep(forTimeInterval: 0.25)
    let p = pk.pointee; pk.pointee = 0; heard = max(heard, p)
    let bar = p < 0.002 ? "--" : String(repeating: "#", count: max(1, Int((20 * log10(p) + 60) / 2)))   // -60..0 dBFS over 30 chars
    print("\r\u{1B}[K" + bar, terminator: ""); fflush(stdout)
}
print("\nloudest level heard: " + (heard < 0.002 ? "silence" : String(format: "%.0f dBFS", 20 * log10(heard))) + ", buffer re-centred \(st[3]) times, played \(st[1]) samples")
