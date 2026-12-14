import CoreAudio
import Foundation

/// AirPods as headphones only. Whenever Bluetooth headphones become the default INPUT, macOS drops them from the high-quality
/// stereo codec to the phone-call codec (HFP, mono 16 kHz), which is why audio turns to mush. This keeps the default input on a
/// non-Bluetooth microphone (the last one you had, else the built-in mic) the instant a Bluetooth device is chosen, so the
/// AirPods stay in the high-quality output mode. Output is never touched.
final class AirPodsGuard {
    private static let key = "AirPodsHeadphonesOnly"
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key); if newValue { enforce(reason: "turned on") } }
    }
    private var started = false
    private var lastGood: AudioDeviceID = 0          // the last non-Bluetooth input that was the default
    private var fixes: [CFTimeInterval] = []         // loop guard: at most 12 corrections per 30 s
    private var blocks: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    func start() {
        guard !started else { return }
        started = true
        let note = current()
        if !isBluetooth(note) { lastGood = note }
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
            var a = addr(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.enforce(reason: selector == kAudioHardwarePropertyDevices ? "device list changed" : "input changed") }
            AudioObjectAddPropertyListenerBlock(system, &a, DispatchQueue.main, block)
            blocks.append((a, block))
        }
        enforce(reason: "start")
    }

    private func isBluetooth(_ id: AudioDeviceID) -> Bool {
        let t = uint(id, kAudioDevicePropertyTransportType)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    private func builtInInput() -> AudioDeviceID? {
        var a = addr(kAudioHardwarePropertyDevices); var n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &n) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(n) / 4)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &n, &ids) == noErr else { return nil }
        return ids.first { id in
            var s = addr(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput); var size: UInt32 = 0
            return uint(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
                && AudioObjectGetPropertyDataSize(id, &s, 0, nil, &size) == noErr && size > 0
        }
    }

    private func alive(_ id: AudioDeviceID) -> Bool {
        id != 0 && uint(id, kAudioDevicePropertyDeviceIsAlive) != 0
    }

    func enforce(reason: String) {
        let now = current()
        if !isBluetooth(now) { lastGood = now; return }
        guard enabled else { return }
        let t = CACurrentMediaTimeSafe()
        fixes.removeAll { t - $0 > 30 }
        guard fixes.count < 12 else { return }
        let target = alive(lastGood) && !isBluetooth(lastGood) ? lastGood : (builtInInput() ?? 0)
        guard target != 0 else { mtlog("airpods guard: no non-Bluetooth microphone to switch to"); return }
        fixes.append(t)
        let status = choose(target)
        mtlog("airpods guard (\(reason)): default input was a Bluetooth device, switched to \(target) → \(status == noErr ? "ok" : "error \(status)")")
    }

    private func CACurrentMediaTimeSafe() -> CFTimeInterval { ProcessInfo.processInfo.systemUptime }
}
