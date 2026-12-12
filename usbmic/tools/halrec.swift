// halrec <seconds> <out.s16> [device-name-part]: record a CoreAudio input device with a HAL IOProc, no
// resampling and no dropped buffers (ffmpeg's avfoundation input drops whole 512-sample buffers).
// Prints the device format and any gaps in the HAL's own sample clock. Output: raw mono s16le.
import CoreAudio
import Foundation

func prop<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ v: inout T) -> OSStatus {
    var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var n = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v)
}
let args = CommandLine.arguments
guard args.count >= 3, let secs = Double(args[1]) else { print("usage: halrec <seconds> <out.s16> [name]"); exit(2) }
let want = args.count > 3 ? args[3] : "EP_2350"
var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
var size: UInt32 = 0
AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
var dev: AudioDeviceID = 0
for id in ids {
    var name: Unmanaged<CFString>?
    if prop(id, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &name) == 0, let s = name?.takeRetainedValue() as String?, s.contains(want) { dev = id; print("device:", s) }
}
guard dev != 0 else { print("no input device matching", want); exit(3) }
var fmt = AudioStreamBasicDescription()
_ = prop(dev, kAudioDevicePropertyStreamFormat, kAudioObjectPropertyScopeInput, &fmt)
print("format: \(fmt.mSampleRate) Hz, \(fmt.mChannelsPerFrame) ch, \(fmt.mBitsPerChannel) bit, flags \(fmt.mFormatFlags)")
let isFloat = fmt.mFormatFlags & kAudioFormatFlagIsFloat != 0
let ch = Int(max(fmt.mChannelsPerFrame, 1))
var out = [Int16](); out.reserveCapacity(Int(secs * fmt.mSampleRate) + 48000)
var calls = 0, gaps = 0, lost = 0.0, nextTime = -1.0
let lock = NSLock()
var procID: AudioDeviceIOProcID?
let st = AudioDeviceCreateIOProcIDWithBlock(&procID, dev, nil) { _, inData, inTime, _, _ in
    let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
    guard let b = abl.first, let p = b.mData else { return }
    lock.lock(); defer { lock.unlock() }
    calls += 1
    let t = inTime.pointee.mSampleTime
    let frames = Int(b.mDataByteSize) / Int(fmt.mBytesPerFrame == 0 ? 4 : fmt.mBytesPerFrame)
    if nextTime >= 0, abs(t - nextTime) > 0.5 { gaps += 1; lost += t - nextTime }
    nextTime = t + Double(frames)
    if isFloat {
        let f = p.bindMemory(to: Float32.self, capacity: frames * ch)
        for i in 0..<frames { out.append(Int16(max(-32768, min(32767, (f[i * ch] * 32768).rounded())))) }
    } else {
        let s = p.bindMemory(to: Int16.self, capacity: frames * ch)
        for i in 0..<frames { out.append(s[i * ch]) }
    }
}
guard st == 0, let pid = procID else { print("IOProc create failed", st); exit(4) }
let st2 = AudioDeviceStart(dev, pid)
guard st2 == 0 else { print("start failed", st2); exit(5) }
Thread.sleep(forTimeInterval: secs)
AudioDeviceStop(dev, pid); AudioDeviceDestroyIOProcID(dev, pid)
lock.lock()
print("callbacks \(calls), samples \(out.count) (\(Double(out.count) / fmt.mSampleRate) s), HAL clock gaps \(gaps), samples lost per HAL clock \(lost)")
out.withUnsafeBufferPointer { FileManager.default.createFile(atPath: args[2], contents: Data(buffer: $0)) }
lock.unlock()
