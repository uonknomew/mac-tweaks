import AppKit
import CoreAudio
import Foundation

/// iPhone audio plays on the Mac while AirPods are the Mac's output. AirPods take only one Bluetooth source, so the Mac keeps them and
/// fetches the iPhone's sound over the USB cable through iOS 27's screen-share audio stream (what Xcode's Mirror uses). A helper
/// (Resources/phoneaudio.py, needs pymobiledevice3) does the streaming; this class runs it only while AirPods are the default output
/// and stops it the moment they leave, which also ends the stream on the phone. While it streams, iOS shows a purple screen-share
/// pill. The older route through the camera-class capture device forced the 9:41 demo bar and is gone.
final class IPhoneAudio {
    private static let key = "IPhoneAudioOnMac"
    private static let pythonKey = "IPhoneAudioPython"
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key); evaluate() }
    }
    private(set) var status = "waiting for AirPods"
    private var helper: Process?
    private var startedAt: CFTimeInterval = 0
    private var failures = 0
    private var retryAt: CFTimeInterval = 0
    private var wasAirPods = false
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var o = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &o, DispatchQueue.main) { [weak self] _, _ in self?.evaluate() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.stopHelper() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.evaluate() }
    }

    /// Apple headphones over Bluetooth as the default output. The model UID ends in Apple's vendor id (4c), so renamed AirPods still count.
    private func airPodsAreOutput() -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return false }
        a.mSelector = kAudioDevicePropertyTransportType
        var transport: UInt32 = 0; size = 4
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &transport) == noErr,
              transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else { return false }
        func text(_ selector: AudioObjectPropertySelector) -> String {
            a.mSelector = selector
            var value: Unmanaged<CFString>?; var n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &n, &value) == noErr, let value else { return "" }
            return value.takeRetainedValue() as String
        }
        return text(kAudioObjectPropertyName).contains("AirPods") || text(kAudioDevicePropertyModelUID).lowercased().hasSuffix(" 4c")
    }

    /// A Python with pymobiledevice3: the one named in defaults, else Application Support/Mac Tweaks/pmd3.
    private func python() -> String? {
        let candidates = [UserDefaults.standard.string(forKey: Self.pythonKey), NSHomeDirectory() + "/Library/Application Support/Mac Tweaks/pmd3/bin/python3"].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func evaluate() {
        let airPods = airPodsAreOutput()
        if airPods != wasAirPods { wasAirPods = airPods; failures = 0; retryAt = 0 }
        guard enabled else { stopHelper(); status = "off"; return }
        guard airPods else { stopHelper(); status = "waiting for AirPods"; return }
        guard helper == nil else { return }
        let wait = retryAt - CACurrentMediaTime()
        if wait > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.evaluate() }; return }
        launch()
    }

    private func launch() {
        guard let script = Bundle.main.path(forResource: "phoneaudio", ofType: "py") else { status = "missing the audio helper"; return }
        guard let python = python() else { status = "needs pymobiledevice3 (a Python with it in Application Support/Mac Tweaks/pmd3)"; return }
        let p = Process(), input = Pipe(), errors = Pipe()
        p.executableURL = URL(fileURLWithPath: python)
        p.arguments = ["-I", "-B", script]
        p.standardInput = input          // closing it (Mac Tweaks quits or crashes) ends the helper and the stream
        p.standardError = errors
        p.standardOutput = FileHandle.nullDevice
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let text = String(data: h.availableData, encoding: .utf8) ?? ""
            for line in text.split(separator: "\n") {
                mtlog("iphone audio: \(line)")
                DispatchQueue.main.async {
                    if line.contains("stream up") { self?.status = "streaming from the iPhone" }
                    else if line.contains("stream stopped") || line.contains("session failed") { self?.status = "waiting for the iPhone on USB" }
                }
            }
        }
        p.terminationHandler = { [weak self] task in
            errors.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self, self.helper === task else { return }
                self.helper = nil
                self.failures = CACurrentMediaTime() - self.startedAt > 60 ? 0 : self.failures + 1
                self.retryAt = CACurrentMediaTime() + (self.failures == 0 ? 2 : min(60, pow(2, Double(self.failures))))
                mtlog("iphone audio: helper ended (\(task.terminationStatus))")
                self.evaluate()
            }
        }
        do { try p.run() } catch { status = "could not start the audio helper"; mtlog("iphone audio: \(error)"); return }
        helper = p; startedAt = CACurrentMediaTime(); status = "waiting for the iPhone on USB"
        mtlog("iphone audio: helper started")
    }

    /// SIGINT lets the helper stop the stream on the phone (the pill goes away) before it exits.
    private func stopHelper() {
        guard let p = helper else { return }
        helper = nil
        if p.isRunning {
            p.interrupt()
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { if p.isRunning { p.terminate() } }
        }
        mtlog("iphone audio: helper stopped")
    }
}
