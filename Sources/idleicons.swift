import Cocoa
import Carbon.HIToolbox

/// Only take ownership of an item that was visible, and only undo our own changes.
final class IdleIcons {
    private let prefs = UserDefaults.standard
    private let input = UserDefaults(suiteName:"com.apple.TextInputMenu")!
    private let center = "com.apple.controlcenter" as CFString
    private var lastUse = Date()
    private var source = ""
    var enabled:Bool {
        get { prefs.bool(forKey:"idleMenuIcons") }
        set { prefs.set(newValue,forKey:"idleMenuIcons"); reveal() }
    }
    var minutes:Double {
        get { max(1,prefs.object(forKey:"idleMenuMinutes") as? Double ?? 10) }
        set { prefs.set(newValue,forKey:"idleMenuMinutes"); reveal() }
    }
    private func musicRecognition(_ set:Int? = nil) -> Int? {
        let key = "MusicRecognition" as CFString
        if let set {
            CFPreferencesSetValue(key,set as CFNumber,center,kCFPreferencesCurrentUser,kCFPreferencesCurrentHost)
            CFPreferencesSynchronize(center,kCFPreferencesCurrentUser,kCFPreferencesCurrentHost)
        }
        return (CFPreferencesCopyValue(key,center,kCFPreferencesCurrentUser,kCFPreferencesCurrentHost) as? NSNumber)?.intValue
    }
    func reveal() {
        lastUse = Date()
        if prefs.bool(forKey:"idleOwnedInput") {
            if !input.bool(forKey:"visible") { input.set(true,forKey:"visible"); input.synchronize() }
            prefs.removeObject(forKey:"idleOwnedInput")
        }
        if prefs.bool(forKey:"idleOwnedMusic") {
            if musicRecognition() == 8 { _ = musicRecognition(24) }
            prefs.removeObject(forKey:"idleOwnedMusic")
        }
        MenuBarHider.shared.item?.isVisible = true
    }
    func tick(collapsed:Bool, inBar:Bool) {
        guard enabled else { return }
        let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        guard let id = TISGetInputSourceProperty(current,kTISPropertyInputSourceID) else { return }
        let name = Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
        if name != source || !collapsed || inBar { source = name; reveal(); return }
        guard Date().timeIntervalSince(lastUse) >= minutes*60 else { return }
        if !prefs.bool(forKey:"idleOwnedInput"), input.bool(forKey:"visible") {
            prefs.set(true,forKey:"idleOwnedInput"); prefs.synchronize()
            input.set(false,forKey:"visible"); input.synchronize()
        }
        if !prefs.bool(forKey:"idleOwnedMusic"), musicRecognition() == 24 {
            prefs.set(true,forKey:"idleOwnedMusic"); prefs.synchronize()
            _ = musicRecognition(8)
        }
        MenuBarHider.shared.item?.isVisible = false
    }
}
