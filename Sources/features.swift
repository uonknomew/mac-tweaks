import Foundation

/// On/off switches for every tweak. The defaults below are what a fresh install starts with: tweaks that change how
/// the Mac behaves for everyone are on; ones that need particular
/// hardware or accounts, take over new keys, move files or windows, keep what you copy or send what you type start off.
enum Feature {
    static let defaults: [String: Bool] = [
        "hoverQuit": true,                    // ⌘W / ⌘Q on what is under the pointer
        "WindowMotionEnabled": true,          // animated Rectangle Pro snapping
        "nativeTabs": true,                   // tab overview sweep in Safari and Finder
        "safariMerge": true,
        "chatFileMove": false,                // moves the cut file to Trash after attaching it
        "screenshotPlacement": true,          // ⌘⇧5 toolbar under the selection
        "dockWatch": true,                    // restart a Dock that keeps reserving space while hidden
        "PerDisplayDockEdgesEnabled": false,  // Dock side per display
        "CursorAppSwitcherEnabled": false,    // ⌘Tab on the pointer's display
        "nativeSwitchFollows": false,         // Apple's ⌘Tab also brings the window to that display
        "searchCenter": false,                // keep Apple's search panel centred
        "glassLauncher": false,               // takes ⌥Space and ⌥⌘E
        "launcherWeb": false,                 // the launcher sends typed text to web services
        "clips": false,                       // clipboard history on ⌥⌘C (keeps what you copy on disk)
        "menuBarHider": false,                // chevron that hides menu-bar icons
        "raycastShine": false,                // the launcher's rim and sheen over Raycast
        "glassRing": false,                   // needs Logi Options+
        "sideButtons": false,                 // needs side buttons remapped to ⌘[ and ⌘]
        "mediaKeys": true,                    // play/pause acts on the window under the pointer
        "keyboardTweaks": false,              // F5 microphone, ⌥F5 sound output, moon key trackpad (built-in keyboard)
        "AirPodsHeadphonesOnly": true,
        "playbackMirror": false,
        "IPhoneAudioOnMac": false,
        "downloadsSync": false,
        "appJanitor": false,
        "noRocket": false,
        "discordPresence": false,
        "altSignIn": false,
        "spotifyBridge": false,
        "trackpadNeedsMouse": true,           // the trackpad only goes off while another mouse is connected
    ]

    static func register() { UserDefaults.standard.register(defaults: defaults) }

    // Read from event taps many times a second, so cached; changes go through `set`.
    private static var cache: [String: Bool] = [:]
    private static let lock = NSLock()

    static func on(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let v = cache[key] { return v }
        let v = UserDefaults.standard.bool(forKey: key)
        cache[key] = v
        return v
    }

    static func set(_ key: String, _ value: Bool) {
        lock.lock(); cache[key] = value; lock.unlock()
        UserDefaults.standard.set(value, forKey: key)
    }

    static func forget(_ key: String) { lock.lock(); cache[key] = nil; lock.unlock() }
}
