import Cocoa

// MARK: - Discord "Playing After Effects" presence
// Like a game: when one of the work apps is open, Discord shows it as your activity ("Playing After Effects",
// profile card: app icon, "Working", time since you started). Talks to the Discord app on this Mac through its local
// IPC socket ($TMPDIR/discord-ipc-N), the same way games do. Each program is its own Discord application so the
// status line reads its name; their IDs live in defaults (discordClientIDs: ae / ps / claude / codex).
// Which app shows: the front one if it's a work app, else the last work app you used that is still open.
// Nothing shows after 15 min away from the keyboard, or when no work app is open.
final class DiscordPresence {
    struct WorkApp { let key: String; let bundle: String; let label: String; let icon: String }
    let apps: [WorkApp] = [
        WorkApp(key: "ae", bundle: "com.adobe.AfterEffects", label: "After Effects",
                icon: "https://upload.wikimedia.org/wikipedia/commons/thumb/c/cb/Adobe_After_Effects_CC_icon.svg/500px-Adobe_After_Effects_CC_icon.svg.png"),
        WorkApp(key: "ps", bundle: "com.adobe.Photoshop", label: "Photoshop",
                icon: "https://upload.wikimedia.org/wikipedia/commons/thumb/a/af/Adobe_Photoshop_CC_icon.svg/500px-Adobe_Photoshop_CC_icon.svg.png"),
        WorkApp(key: "claude", bundle: "com.anthropic.claudefordesktop", label: "Claude",
                icon: "https://upload.wikimedia.org/wikipedia/commons/thumb/b/b0/Claude_AI_symbol.svg/500px-Claude_AI_symbol.svg.png"),
        WorkApp(key: "codex", bundle: "com.openai.codex", label: "Codex",
                icon: "https://upload.wikimedia.org/wikipedia/commons/thumb/0/04/ChatGPT_logo.svg/500px-ChatGPT_logo.svg.png"),
    ]
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "discordPresence") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "discordPresence"); if !newValue { q.async { self.disconnect() } } }
    }
    // read fresh each time so `defaults write com.uonknomew.mactweaks discordClientIDs …` takes effect without a restart
    var clientIDs: [String: String] {
        CFPreferencesAppSynchronize("com.uonknomew.mactweaks" as CFString)
        return UserDefaults.standard.dictionary(forKey: "discordClientIDs") as? [String: String] ?? [:]
    }

    let q = DispatchQueue(label: "mactweaks.discord")
    var timer: DispatchSourceTimer?
    var lastUsed: [String: Date] = [:]      // key → when it was last the front app
    var shown: String?                      // key currently shown
    var candidate: String?, candidateSince = Date()
    var sessionStart: Date?, lastWorkSeen: Date?
    var fd: Int32 = -1, connectedID = ""
    var status = "off"

    func start() {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 3, repeating: 5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func tick() {
        guard enabled else { if fd >= 0 { disconnect() }; status = "off"; return }
        let running = NSWorkspace.shared.runningApplications
        let now = Date()
        let ids = clientIDs
        // only apps that have their Discord app ID count (an app without one never hides the others)
        let usable = apps.filter { ids[$0.key] != nil }
        func app(for bundle: String?) -> WorkApp? { guard let b = bundle else { return nil }; return usable.first { b.hasPrefix($0.bundle) } }
        let front = app(for: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        if let f = front { lastUsed[f.key] = now }
        let open = usable.filter { a in running.contains { ($0.bundleIdentifier ?? "").hasPrefix(a.bundle) } }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        var want: WorkApp? = front ?? open.max { (lastUsed[$0.key] ?? .distantPast) < (lastUsed[$1.key] ?? .distantPast) }
        if idle > 15 * 60 { want = nil }
        if want == nil && usable.isEmpty { status = "no Discord app IDs yet" }

        // a work session: starts with the first work app, survives short breaks (10 min)
        if want != nil {
            if sessionStart == nil || now.timeIntervalSince(lastWorkSeen ?? now) > 600 { sessionStart = now }
            lastWorkSeen = now
        }
        // switch apps only once the new one has been the choice for 20 s (alt-tabbing doesn't spam Discord)
        let key = want?.key
        if key != candidate { candidate = key; candidateSince = now }
        let settled = key == nil ? now.timeIntervalSince(candidateSince) > 30 : (shown == nil || now.timeIntervalSince(candidateSince) > 20)
        if key != shown && settled {
            shown = key
            if let w = want { show(w) } else { disconnect(); status = "nothing open" }
        } else if fd >= 0 {
            pump()                              // answer Discord's pings, notice if it went away
            if fd < 0, let s = shown, let w = apps.first(where: { $0.key == s }) { show(w) }
        } else if let s = shown, let w = apps.first(where: { $0.key == s }) {
            show(w)                             // Discord was restarted: reconnect
        }
    }

    func show(_ w: WorkApp) {
        guard let id = clientIDs[w.key] else { return }
        if connectedID != id { disconnect(); guard connect(id) else { status = "Discord not running"; return } }
        var activity: [String: Any] = [
            "type": 0,
            "details": "Working",
            "assets": ["large_image": w.icon, "large_text": w.label],
            "instance": false,
        ]
        if let s = sessionStart { activity["timestamps"] = ["start": Int(s.timeIntervalSince1970)] }
        send(op: 1, ["cmd": "SET_ACTIVITY", "args": ["pid": Int(getpid()), "activity": activity], "nonce": UUID().uuidString])
        // Discord answers right away: log a refusal instead of assuming it worked
        if let (_, reply) = readFrame(), (reply["evt"] as? String) == "ERROR" {
            mtlog("discord: refused \(reply["data"] ?? "")")
            status = "Discord refused the status"
            return
        }
        status = "showing \(w.label)"
        mtlog("discord: showing \(w.label)")
    }

    // MARK: IPC
    func connect(_ id: String) -> Bool {
        let dir = NSTemporaryDirectory()
        for i in 0..<10 {
            let path = (dir as NSString).appendingPathComponent("discord-ipc-\(i)")
            let s = socket(AF_UNIX, SOCK_STREAM, 0)
            if s < 0 { continue }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            _ = withUnsafeMutableBytes(of: &addr.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(p.count - 1))) } }
            let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
            if !ok { close(s); continue }
            var tv = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var one: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            fd = s
            send(op: 0, ["v": 1, "client_id": id])
            if let (op, body) = readFrame(), op == 1, (body["evt"] as? String) == "READY" {
                connectedID = id
                return true
            }
            mtlog("discord: handshake refused")
            disconnect()
            return false
        }
        return false
    }

    func disconnect() {
        if fd >= 0 { close(fd) }   // closing the socket clears the activity
        fd = -1; connectedID = ""
    }

    func send(op: UInt32, _ obj: [String: Any]) {
        guard fd >= 0, let json = try? JSONSerialization.data(withJSONObject: obj) else { return }
        var frame = Data()
        var o = op.littleEndian, l = UInt32(json.count).littleEndian
        frame.append(Data(bytes: &o, count: 4)); frame.append(Data(bytes: &l, count: 4)); frame.append(json)
        let n = frame.withUnsafeBytes { write(fd, $0.baseAddress, frame.count) }
        if n != frame.count { disconnect() }
    }

    func readFrame() -> (UInt32, [String: Any])? {
        guard fd >= 0 else { return nil }
        var head = [UInt8](repeating: 0, count: 8)
        guard recvAll(&head) else { return nil }
        let op = UInt32(head[0]) | UInt32(head[1]) << 8 | UInt32(head[2]) << 16 | UInt32(head[3]) << 24
        let len = Int(UInt32(head[4]) | UInt32(head[5]) << 8 | UInt32(head[6]) << 16 | UInt32(head[7]) << 24)
        guard len < 1 << 20 else { disconnect(); return nil }
        var body = [UInt8](repeating: 0, count: len)
        guard recvAll(&body) else { return nil }
        let obj = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any] ?? [:]
        return (op, obj)
    }

    func recvAll(_ buf: inout [UInt8]) -> Bool {
        var got = 0
        let total = buf.count
        while got < total {
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, total - got, 0) }
            if n <= 0 { if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) && got == 0 { return false }; disconnect(); return false }
            got += n
        }
        return true
    }

    // read whatever Discord sent since last time (non-blocking): answer pings, drop the connection if it closed
    func pump() {
        guard fd >= 0 else { return }
        var tv = timeval(tv_sec: 0, tv_usec: 1000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        while fd >= 0, let (op, body) = readFrame() {
            if op == 3 { send(op: 4, body) }
            if op == 2 { disconnect() }
        }
        if fd >= 0 { var t2 = timeval(tv_sec: 2, tv_usec: 0); setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t2, socklen_t(MemoryLayout<timeval>.size)) }
    }
}
