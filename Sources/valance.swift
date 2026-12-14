import AppKit
import SwiftUI
import Carbon.HIToolbox

// MARK: - Menu bar
// A chevron that hides menu-bar icons with macOS's own per-app switches (was the Valance app).

func vlog(_ s: String) { mtlog("menu bar: " + s) }

struct MenuApp: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: NSImage?
    let running: Bool
}

final class MenuBarHider: NSObject {
    static let shared = MenuBarHider()
    static let oldID = "com.uonknomew.valance"
    static let chevronName = "ValanceChevron"
    private let d = UserDefaults.standard
    /// the Mac Tweaks menu, offered on right-click
    var menu: NSMenu?
    var onRunning: ((Bool) -> Void)?

    var hidden: Set<String> { get { list("menuBarHidden", "hidden") } set { d.set(newValue.sorted(), forKey: "menuBarHidden"); changed() } }
    var buried: Set<String> { get { list("menuBarBuried", "buried") } set { d.set(newValue.sorted(), forKey: "menuBarBuried"); changed() } }
    var rehide: Double { get { d.object(forKey: "menuBarRehide") as? Double ?? (UserDefaults(suiteName: Self.oldID)?.object(forKey: "rehide") as? Double ?? 3) } set { d.set(newValue, forKey: "menuBarRehide") } }
    private func list(_ k: String, _ old: String) -> Set<String> {
        let v = d.stringArray(forKey: k) ?? UserDefaults(suiteName: Self.oldID)?.stringArray(forKey: old) ?? []
        return Set(v).subtracting([Bundle.main.bundleIdentifier ?? "", Self.oldID, "com.uonknomew.clips"])
    }

    let idle = IdleIcons()
    private var idleTimer: Timer?
    func watchIdle() {
        idle.reveal()
        idleTimer = Timer.scheduledTimer(withTimeInterval:0.35,repeats:true) { [weak self] _ in
            guard let self else { return }
            self.idle.tick(collapsed:self.item == nil || self.collapsed, inBar:self.pointerInMenuBar())
        }
    }
    var item: NSStatusItem?
    private let nativeAccess = NativePreferencesAccess()
    private let nativeVisibility = NativeVisibility()
    var collapsed = false
    var pinned = false
    var fullOpen = false
    var expandedAt = Date.distantPast
    var outsideSince = Date()
    var lastClick = Date.distantPast
    var lastPointer = CGPoint.zero
    var lastMove = Date()
    var seenWithIcon = Set<String>()
    private var appsWatch: NSKeyValueObservation?
    private var reapply: DispatchWorkItem?
    private var timers: [Timer] = []
    private var clickMonitor: Any?
    private var ncKey = LauncherHotKey()
    private var observing = false
    /// kept in the bar for now although set to hide, because its own app asked; never saved
    var shownNow: Set<String> = []

    var enabled: Bool { Feature.on("menuBarHider") }
    var running: Bool { item != nil }

    func start() {
        idle.reveal()
        guard enabled, item == nil else { return }
        do { try nativeVisibility.recover() }
        catch { vlog("no access to the menu-bar settings yet: \(error.localizedDescription)"); return }
        d.removeObject(forKey: "menuBarRestarted")
        let it = NSStatusBar.system.statusItem(withLength: 24)     // fixed: switching symbols must not nudge it
        it.autosaveName = Self.chevronName
        it.button?.target = self
        it.button?.action = #selector(clicked)
        it.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item = it
        scanIcons()
        timers = [Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.scanIcons(); if self?.collapsed == true { self?.updateChevron() } },
                  Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }]
        collapse()
        appsWatch = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, change in
            guard change.kind == .insertion else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reapply?.cancel()
                let w = DispatchWorkItem { [weak self] in self?.changed() }
                self.reapply = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
            }
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, !self.collapsed, !self.pointerInMenuBar() else { return }
            self.collapse()
        }
        // ⌃⌥⌘N toggles Notification Center (the mouse swipe sends it)
        ncKey.register(id: 60, keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey | cmdKey)) { [weak self] in self?.toggleNotifications() }
        observe()
        onRunning?(true)
    }

    func stop() {
        guard item != nil else { return }
        timers.forEach { $0.invalidate() }; timers = []
        appsWatch = nil
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        ncKey.unregister(id: 60)
        restore()
        if let it = item { NSStatusBar.system.removeStatusItem(it) }
        item = nil
        onRunning?(false)
    }

    /// Switched on in Settings. macOS keeps its menu-bar switches in Control Center's folder, so the first time asks for that one folder.
    func turnOn() {
        do { try nativeVisibility.recover() }
        catch {
            NSApp.activate(ignoringOtherApps: true)
            // already granted and restarted once, and it still fails: say why instead of asking again
            if d.bool(forKey: "menuBarRestarted") {
                d.removeObject(forKey: "menuBarRestarted"); Feature.set("menuBarHider", false)
                NSAlert(error: error).runModal(); return
            }
            do { guard try nativeAccess.requestAccess() else { return } }
            catch { vlog("access: \(error.localizedDescription)"); NSAlert(error: error).runModal(); return }
            Feature.set("menuBarHider", true)
            do { try nativeVisibility.recover() }          // a refused folder is remembered until the app restarts
            catch { d.set(true, forKey: "menuBarRestarted"); relaunchMacTweaks(page: .menubar); return }
        }
        Feature.set("menuBarHider", true)
        start()
    }

    /// Gives every switch back (quitting Mac Tweaks must not leave icons hidden).
    func restore() { idle.reveal(); do { try nativeVisibility.recover() } catch { vlog("restore: \(error.localizedDescription)") } }

    private func observe() {
        guard !observing else { return }
        observing = true
        let c = DistributedNotificationCenter.default()
        c.addObserver(forName: Notification.Name("com.uonknomew.valance.nc"), object: nil, queue: .main) { [weak self] _ in self?.toggleNotifications() }
        // an app listed in the "menuBarPinSenders" default can keep its own icon out: "<bundle id>=1", then "=0"
        c.addObserver(forName: Notification.Name("com.uonknomew.valance.pin"), object: nil, queue: .main) { [weak self] note in
            guard let self, let parts = (note.object as? String)?.split(separator: "="), parts.count == 2, (UserDefaults.standard.stringArray(forKey: "menuBarPinSenders") ?? []).contains(String(parts[0])) else { return }
            if parts[1] == "1" { self.shownNow.insert(String(parts[0])) } else { self.shownNow.remove(String(parts[0])) }
            self.changed()
        }
    }

    /// Moves everything over from the Valance app: one folder grant, then Valance is quit and put away.
    func takeOver() {
        do {
            do { try nativeVisibility.recover() }
            catch { guard try nativeAccess.requestAccess() else { return } }
        } catch { vlog("access: \(error.localizedDescription)"); return }
        let old = NSRunningApplication.runningApplications(withBundleIdentifier: Self.oldID)
        old.forEach { $0.terminate() }                              // quitting restores its switches
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let fm = FileManager.default, home = NSHomeDirectory()
            let keep = home + "/Library/Application Support/Mac Tweaks/retired"
            try? fm.createDirectory(atPath: keep, withIntermediateDirectories: true)
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["bootout", "gui/\(getuid())/\(Self.oldID)"]; try? p.run(); p.waitUntilExit()
            try? fm.moveItem(atPath: home + "/Library/LaunchAgents/\(Self.oldID).plist", toPath: keep + "/\(Self.oldID).plist")
            // Keep the original application available for rollback.
            Feature.set("menuBarHider", true)
            // CoreFoundation remembers a refused folder for the life of a process: start afresh
            self.d.synchronize()
            let bar = Process(); bar.executableURL = URL(fileURLWithPath: "/usr/bin/killall"); bar.arguments = ["MenuBarAgent"]
            try? bar.run(); bar.waitUntilExit()
            exit(1)                                                  // the launch agent starts Mac Tweaks again
        }
    }

    private func changed() {
        guard item != nil else { return }
        if collapsed { collapse() } else if !fullOpen { expand() }
    }

    func tick() {
        guard nativeVisibility.lastError == nil else { return }
        let inBar = pointerInMenuBar()
        let p = NSEvent.mouseLocation
        if p != lastPointer { lastPointer = p; if inBar { lastMove = Date() } }
        if !collapsed {
            // Only activity in the menu bar keeps it open.
            if Date().timeIntervalSince(max(lastMove, expandedAt, lastClick)) > 10 { vlog("idle 10 s: compacting"); collapse(); return }
            if inBar || pinned { outsideSince = Date() }
            else if Date().timeIntervalSince(outsideSince) > rehide { vlog("collapse: pointer left the bar"); collapse() }
        }
    }

    func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: "Valance")?.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
    }

    /// The pointer is on a menu bar (any display), away from the far-left app menus.
    func pointerInMenuBar() -> Bool {
        let p = NSEvent.mouseLocation
        guard let s = NSScreen.screens.first(where: { $0.frame.contains(p) }) else { return false }
        let barHeight = max(24, s.frame.maxY - s.visibleFrame.maxY)
        return p.y >= s.frame.maxY - barHeight - 2 && p.x > s.frame.minX + s.frame.width * 0.4
    }

    @objc func clicked() {
        // macOS 27 can deliver one physical click twice; the second would undo the first
        if Date().timeIntervalSince(lastClick) < 0.25 { return }
        lastClick = Date()
        if NSApp.currentEvent?.type == .rightMouseUp, let menu { item?.menu = menu; item?.button?.performClick(nil); item?.menu = nil; return }
        // MenuBarAgent forwards the click and can drop the modifier keys, so read the keyboard too
        let opt = NSEvent.modifierFlags.contains(.option) || NSApp.currentEvent?.modifierFlags.contains(.option) == true
        if opt && !fullOpen { expand(all: true); return }
        if collapsed { expand() } else { collapse() }
    }

    /// Collapsed, and a plain click would reveal nothing (the "behind the chevron" apps aren't running or aren't held by Valance),
    /// while ⌥-only apps are waiting: the chevron says so.
    var optionOnly: Bool {
        guard collapsed else { return false }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let held = nativeVisibility.heldHidden(among: hidden.union(buried))
        let plain = hidden.filter { held.contains($0) && running.contains($0) }
        let option = buried.filter { held.contains($0) && running.contains($0) }
        return plain.isEmpty && !option.isEmpty
    }

    func updateChevron() {
        if optionOnly {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [NSColor.systemOrange]))
            let img = NSImage(systemSymbolName: "option", accessibilityDescription: "Mac Tweaks")?.withSymbolConfiguration(cfg)
            img?.isTemplate = false
            item?.button?.image = img
            item?.button?.toolTip = "Mac Tweaks — nothing behind the chevron right now; ⌥-click shows the ⌥-only icons"
            return
        }
        // never use contentTintColor on a status item: once cleared it stops following the bar and draws black.
        // The normal chevron is a template (follows the bar); the kept-open one has the mint baked in.
        let name = collapsed ? "chevron.compact.left" : fullOpen ? "chevron.right.2" : "chevron.compact.right"
        var cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        if pinned { cfg = cfg.applying(.init(paletteColors: [NSColor(red: 0.45, green: 0.85, blue: 0.62, alpha: 1)])) }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "Mac Tweaks")?.withSymbolConfiguration(cfg)
        img?.isTemplate = !pinned
        item?.button?.image = img
        item?.button?.toolTip = collapsed ? "Mac Tweaks — click to show hidden icons, ⌥-click to show everything (right-click: options)"
            : pinned ? "Kept open — click to hide icons again" : "Click to keep open"
    }

    /// macOS helpers that only start when needed are never in the lists.
    func collapse() {
        do {
            try nativeVisibility.setHidden(hidden.union(buried).subtracting(shownNow))
            collapsed = true; pinned = false; fullOpen = false
            updateChevron()
        } catch { failed(error) }
    }

    func expand(all: Bool = false) {
        do {
            try nativeVisibility.setHidden(all ? [] : buried.subtracting(shownNow))
            if collapsed { expandedAt = Date() }
            collapsed = false; pinned = true
            fullOpen = all || buried.isEmpty
            outsideSince = Date()
            updateChevron()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.scanIcons() }
        } catch { failed(error) }
    }

    private func failed(_ error: Error) {
        item?.button?.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Mac Tweaks")
        item?.button?.toolTip = error.localizedDescription
        vlog("update failed: \(error.localizedDescription)")
    }

    /// Clicks the clock, which is what opens and closes Notification Center.
    func toggleNotifications() {
        let mouse = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        DispatchQueue.global(qos: .userInitiated).async {
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier else { return }
            func attr(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var x: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &x) == .success ? x : nil }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            var rects: [CGRect] = [], visited = 0
            func visit(_ e: AXUIElement, _ depth: Int) {
                guard depth <= 4, visited < 200 else { return }; visited += 1
                if (attr(e, "AXIdentifier") as? String) == "com.apple.menuextra.clock" {
                    var p = CGPoint.zero, s = CGSize.zero
                    if let a = attr(e, kAXPositionAttribute), let b = attr(e, kAXSizeAttribute),
                       AXValueGetValue(a as! AXValue, .cgPoint, &p), AXValueGetValue(b as! AXValue, .cgSize, &s), s.width > 0 { rects.append(CGRect(origin: p, size: s)) }
                    return
                }
                for name in [kAXChildrenAttribute, "AXExtrasMenuBar"] {
                    if let children = attr(e, name) as? [AXUIElement] { for c in children { visit(c, depth + 1) } }
                    else if let child = attr(e, name), CFGetTypeID(child) == AXUIElementGetTypeID() { visit(child as! AXUIElement, depth + 1) }
                }
            }
            visit(app, 0)
            let at = CGPoint(x: mouse.x, y: top - mouse.y)
            let bounds = CGDisplayBounds
            var display: CGDirectDisplayID = 0; var n: UInt32 = 0
            CGGetDisplaysWithPoint(at, 1, &display, &n)
            guard let r = rects.first(where: { n > 0 && bounds(display).contains(CGPoint(x: $0.midX, y: $0.midY)) }) ?? rects.first else { return }
            let point = CGPoint(x: r.midX, y: r.midY)
            for t in [CGEventType.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: t, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
            if hypot(at.x - point.x, at.y - point.y) > 4 {
                Thread.sleep(forTimeInterval: 0.05); CGWarpMouseCursorPosition(at); CGAssociateMouseAndMouseCursorPosition(1)
            }
        }
    }

    static let systemAgents: Set<String> = ["com.apple.MenuBarAgent", "com.apple.TextInputMenuAgent", "com.apple.controlcenter",
                                             "com.apple.systemuiserver", "com.apple.Spotlight", "com.apple.notificationcenterui"]

    /// Asking every app over Accessibility can stall on a busy app, so it never runs on the main thread
    /// (it used to, right after each click — that was the freezing).
    let scanQueue = DispatchQueue(label: "mactweaks.menubar.scan", qos: .utility)
    var scanning = false
    func scanIcons() {
        guard !scanning else { return }
        scanning = true
        let own = Bundle.main.bundleIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy != .prohibited }
            .compactMap { a -> (String, pid_t)? in
                guard let id = a.bundleIdentifier, !MenuBarHider.systemAgents.contains(id), id != own, !seenWithIcon.contains(id) else { return nil }
                return (id, a.processIdentifier)
            }
        scanQueue.async { [weak self] in
            var found: [String] = []
            for (id, pid) in apps {
                let el = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(el, 0.25)
                var bar: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, "AXExtrasMenuBar" as CFString, &bar) == .success, let b = bar else { continue }
                var kids: CFTypeRef?
                AXUIElementCopyAttributeValue(b as! AXUIElement, "AXChildren" as CFString, &kids)
                if ((kids as? [AXUIElement])?.count ?? 1) > 0 { found.append(id) }
            }
            DispatchQueue.main.async { guard let self else { return }; self.seenWithIcon.formUnion(found); self.scanning = false }
        }
    }

    func menuApps() -> [MenuApp] {
        let running = NSWorkspace.shared.runningApplications
        var out: [MenuApp] = []
        for id in seenWithIcon.union(hidden).union(buried) {
            let r = running.first { $0.bundleIdentifier == id }
            let url = r?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            let info = url.flatMap { Bundle(url: $0)?.infoDictionary }
            let name = r?.localizedName ?? (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
                ?? url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
            out.append(MenuApp(id: id, name: name, icon: r?.icon ?? url.map { NSWorkspace.shared.icon(forFile: $0.path) }, running: r != nil))
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

}

/// Three spots for an app's menu-bar icon: always in the bar, behind the chevron, or only on ⌥-click.
struct ModePicker: View {
    static let mint = Color(red: 0.45, green: 0.85, blue: 0.62)
    static let modes: [(Int, String, String, Color, String)] = [
        (0, "eye.fill", "In the bar", mint, "always visible"),
        (1, "eye.slash.fill", "Behind the chevron", .secondary, "shows when you click the chevron"),
        (2, "option", "Only with ⌥", .orange, "stays hidden until you ⌥-click the chevron"),
    ]
    let mode: Int
    let set: (Int) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(ModePicker.modes, id: \.0) { m in
                Button { set(m.0) } label: {
                    Image(systemName: m.1).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(mode == m.0 ? AnyShapeStyle(m.3) : AnyShapeStyle(.tertiary))
                        .frame(width: 30, height: 24)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(mode == m.0 ? 0.12 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(m.2): \(m.4)")
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.black.opacity(0.18)))
    }
}
