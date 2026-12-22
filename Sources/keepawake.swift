import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac awake for a chosen time (or until switched off). Not remembered across launches on purpose: a
/// forgotten switch should never leave the Mac awake for good. The assertion also ends when the app quits.
final class KeepAwake {
    static let shared = KeepAwake()
    static let choices: [(String, Int)] = [("30 minutes", 30), ("1 hour", 60), ("4 hours", 240), ("Until I turn it off", 0)]
    var minutes = 60
    var onChange: (() -> Void)?
    private var assertion: IOPMAssertionID = 0
    private var timer: Timer?
    private(set) var endsAt: Date?

    var enabled: Bool {
        get { assertion != 0 }
        set { newValue ? begin() : end() }
    }

    var status: String {
        guard enabled else { return "" }
        guard let endsAt else { return "Awake until you turn it off." }
        let f = DateFormatter(); f.timeStyle = .short
        return "Awake until \(f.string(from: endsAt))."
    }

    private func begin() {
        guard assertion == 0 else { return }
        let r = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "Mac Tweaks: Keep Awake" as CFString, &assertion)
        guard r == kIOReturnSuccess else { assertion = 0; mtlog("keep awake: could not start (\(r))"); return }
        endsAt = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
        timer?.invalidate()
        if let endsAt {
            timer = Timer.scheduledTimer(withTimeInterval: endsAt.timeIntervalSinceNow, repeats: false) { [weak self] _ in self?.end() }
        }
        mtlog("keep awake: on" + (minutes > 0 ? " for \(minutes) min" : ""))
    }

    private func end() {
        timer?.invalidate(); timer = nil; endsAt = nil
        guard assertion != 0 else { return }
        IOPMAssertionRelease(assertion); assertion = 0
        mtlog("keep awake: off")
        DispatchQueue.main.async { self.onChange?() }
    }
}
