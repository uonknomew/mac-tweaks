import AppKit
import Network

/// Tells the Spotify page how much of its window the auto-hide Dock is covering, so it can slide out of the way.
/// Served as server-sent events on 127.0.0.1:47821/dock: "data: left right bottom" in points, only when it changes.
/// Works only while a page is connected, and off the main thread (Accessibility reads can block).
final class DockReport {
    private let queue = DispatchQueue(label: "mt.dockreport")
    private var clients: [NWConnection] = []
    private var timer: DispatchSourceTimer?
    private var last = ""

    func add(_ c: NWConnection) {
        queue.async {
            self.clients.append(c)
            self.send("data: \(self.last.isEmpty ? "0 0 0" : self.last)\n\n", to: c)
            guard self.timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(50))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
        }
    }

    func remove(_ c: NWConnection) {
        queue.async {
            self.clients.removeAll { $0 === c }
            if self.clients.isEmpty { self.timer?.cancel(); self.timer = nil }
        }
    }

    private func send(_ s: String, to c: NWConnection) {
        c.send(content: s.data(using: .utf8)!, completion: .contentProcessed { [weak self] e in if e != nil { self?.remove(c) } })
    }

    private func tick() {
        let now = insets()
        guard now != last else { return }
        last = now
        clients.forEach { send("data: \(now)\n\n", to: $0) }
    }

    private func dockFrame() -> CGRect? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        func attr(_ e: AXUIElement, _ n: String) -> CFTypeRef? {
            var x: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, n as CFString, &x) == .success ? x : nil
        }
        for list in (attr(app, kAXChildrenAttribute) as? [AXUIElement]) ?? [] where (attr(list, kAXRoleAttribute) as? String) == "AXList" {
            var p = CGPoint.zero, s = CGSize.zero
            guard let pv = attr(list, kAXPositionAttribute), let sv = attr(list, kAXSizeAttribute) else { return nil }
            AXValueGetValue(pv as! AXValue, .cgPoint, &p)
            AXValueGetValue(sv as! AXValue, .cgSize, &s)
            return CGRect(origin: p, size: s)
        }
        return nil
    }

    private func spotifyFrame() -> CGRect? {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").map { $0.processIdentifier })
        guard !pids.isEmpty, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 && pids.contains(w[kCGWindowOwnerPID as String] as? pid_t ?? 0) {
            if let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.width > 300, r.height > 300 { return r }
        }
        return nil
    }

    private func insets() -> String {
        guard let dock = dockFrame(), let win = spotifyFrame() else { return "0 0 0" }
        let hit = dock.intersection(win)
        guard !hit.isNull, hit.width > 6, hit.height > 6 else { return "0 0 0" }
        let gap: CGFloat = 8   // the Dock's glass extends a little past its item list
        if dock.height > dock.width {
            return dock.midX < win.midX ? "\(Int(dock.maxX - win.minX + gap)) 0 0" : "0 \(Int(win.maxX - dock.minX + gap)) 0"
        }
        return dock.midY > win.midY ? "0 0 \(Int(win.maxY - dock.minY + gap))" : "0 0 0"
    }
}
