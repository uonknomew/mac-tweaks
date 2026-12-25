import AppKit
import AVFoundation

// MARK: - Lyric Card: a short link that opens the card, and one click to the iPhone
// Each shared card is one small page with its video in a public GitHub Pages repo of yours (Settings > Integrations > Spotify bridge, "owner/name";
// off while empty). It goes there with the GitHub command line tool you are signed in with; Mac Tweaks never sees or keeps a password.
final class CardShare {
    struct Card { var live: Live, title, artist, lines, uri, name: String }
    /// what the page plays by itself: the words with their times, colours, the beat, the cover and the still for chats
    struct Live: Codable {
        var lines: [String], w: [[Double]], dur: Double, pal: [[Int]], style: String, env: String, cover: Data?, still: Data?, tall: Int?
        var ok: Bool {
            !lines.isEmpty && lines.count <= 60 && lines.allSatisfy { $0.count <= 600 } && w.count == lines.count && w.allSatisfy { !$0.isEmpty && $0.count <= 200 && $0.allSatisfy { $0.isFinite && $0 >= 0 } }
                && dur > 0 && dur < 200 && pal.count == 3 && pal.allSatisfy { $0.count == 3 && $0.allSatisfy { (0...255).contains($0) } }
                && ["aurora", "karaoke", "kinetic", "glitch"].contains(style) && Self.beat(env) && (1000...2000).contains(tall ?? 1080)
                && [cover, still].allSatisfy { $0.map { $0.starts(with: [0xFF, 0xD8, 0xFF]) } ?? false }
        }
        static func beat(_ s: String) -> Bool { s.count < 8000 && s.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLowercase) } }
        /// safe inside a script tag
        func page() throws -> String {
            var d = self; d.cover = nil; d.still = nil; d.tall = nil
            return String(decoding: try JSONEncoder().encode(d), as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
        }
    }
    struct Sung: Codable { var env: String, w: [[Double]]? }   // the beat, and when each word is really sung
    /// a body is: length, JSON, MP4
    static func unpack<T: Decodable>(_ d: Data, _ type: T.Type) -> (T, Data)? {
        guard d.count > 4 else { return nil }
        let d = Data(d), n = d.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard n > 1, n < 6_000_000, d.count > 4 + n, let o = try? JSONDecoder().decode(type, from: d.subdata(in: 4..<4 + n)) else { return nil }
        return (o, d.subdata(in: 4 + n..<d.count))
    }
    struct Answer { var url: String, phone: String, note = "" }   // phone: "story", "opened", "airdrop", "failed" (note says why) or ""
    struct Problem: LocalizedError { var errorDescription: String?; init(_ s: String) { errorDescription = s } }

    private let q = DispatchQueue(label: "mactweaks.cardshare", qos: .userInitiated)
    private(set) var step = ""      // main thread
    private var busy = false        // main thread
    static let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    private static var repo: String { UserDefaults.standard.string(forKey: "cardLinksRepo") ?? "" }
    static func valid(_ r: String) -> Bool { r.range(of: #"^[A-Za-z0-9-]{1,39}/[A-Za-z0-9._-]{1,100}$"#, options: .regularExpression) != nil }
    var ready: Bool { Self.gh != nil && Self.valid(Self.repo) }

    // A card goes online in two parts. GitHub needs most of a minute to show a new page, so the page, its picture and the silent preview for
    // chats leave the moment the button is pressed, while Spotify still plays the lines. The sound and the full video follow.
    private var waiting: [String: Card] = [:]   // q
    func begin(_ clip: Data, _ card: Card, _ done: @escaping (Result<String, Error>) -> Void) {
        guard ready else { done(.failure(Problem("Card links aren't set up."))); return }
        let repo = Self.repo
        q.async {
            do {
                self.hangUp(); self.call = self.dial()
                let id = try self.page(clip, card, repo); self.waiting[id] = card
                // Spotify was closed meanwhile: no half card stays online
                self.q.asyncAfter(deadline: .now() + 600) { if self.waiting.removeValue(forKey: id) != nil { self.hangUp(); self.erase(id, repo); try? self.push(repo, "Unfinished card") } }
                DispatchQueue.main.async { done(.success(id)) }
                try? self.push(repo, "Card " + id)              // no internet right now: the second part tries again
            } catch { self.hangUp(); DispatchQueue.main.async { done(.failure(error)) } }
        }
    }
    func finish(_ id: String, _ sung: Sung, _ data: Data, toPhone: Bool, _ done: @escaping (Result<Answer, Error>) -> Void) {
        run(toPhone, done) { repo in
            let dir = Self.folder(repo), full = dir.appendingPathComponent("v/\(id).mp4"), fm = FileManager.default
            if var card = self.waiting[id] {
                card.live.env = sung.env
                if let w = sung.w, w.map(\.count) == card.live.w.map(\.count), w.joined().allSatisfy(\.isFinite) { let end = card.live.dur; card.live.w = w.map { $0.map { min(max($0, 0), end) } } }
                // A repo that GitHub publishes from its branch starts over with every push, so there the sound waits until the page is up.
                let first = !toPhone && !fm.fileExists(atPath: dir.appendingPathComponent(".github/workflows").path) ? Result { try self.untilLive(Self.base(repo), id) } : nil
                if toPhone {
                    // the iPhone gets the video from this Mac at once, the page's sound goes up beside it. run() waits for both
                    try data.write(to: Self.film(id)); let g = DispatchGroup(); g.enter()
                    DispatchQueue.global(qos: .userInitiated).async { self.sent = Result { try self.sound(data, card, id, repo, video: false) }; g.leave() }
                    self.sending = (g, id, { self.waiting[id] = nil; try data.write(to: full); try self.push(repo, "Video of card " + id) })
                } else {
                    try self.sound(data, card, id, repo, video: false); self.waiting[id] = nil
                    // the full video is only for "Instagram story" on the page: the link doesn't wait for it
                    self.q.async { try? data.write(to: full); try? self.push(repo, "Video of card " + id) }
                    if let first { try first.get() } else { try self.untilLive(Self.base(repo), id) }
                }
            } else {
                guard id.range(of: "^[a-z0-9]{6}$", options: .regularExpression) != nil, fm.fileExists(atPath: dir.appendingPathComponent("v/\(id).m4a").path) else { throw Problem("Mac Tweaks was restarted. Try again.") }
                if !fm.fileExists(atPath: full.path) { try data.write(to: full) }
                try self.push(repo, "Video of card " + id)
                if !toPhone { try self.untilLive(Self.base(repo), id) }
            }
            return Self.base(repo) + "/" + id
        }
    }
    /// the recording was cancelled: take the page away again
    func drop(_ id: String) {
        let repo = Self.repo
        q.async { guard self.waiting.removeValue(forKey: id) != nil else { return }; self.hangUp(); self.erase(id, repo); try? self.push(repo, "Cancelled card") }
    }
    /// a card that is already online, once more
    func again(_ id: String, toPhone: Bool, _ done: @escaping (Result<Answer, Error>) -> Void) {
        run(toPhone, done) { repo in
            guard id.range(of: "^[a-z0-9]{6}$", options: .regularExpression) != nil,
                  FileManager.default.fileExists(atPath: Self.folder(repo).appendingPathComponent(id + ".html").path) else { throw Problem("That card isn't online any more.") }
            if !toPhone { try self.untilLive(Self.base(repo), id) }
            return Self.base(repo) + "/" + id
        }
    }
    private func run(_ toPhone: Bool, _ done: @escaping (Result<Answer, Error>) -> Void, _ link: @escaping (String) throws -> String) {
        guard ready else { done(.failure(Problem("Card links aren't set up."))); return }
        guard !busy else { done(.failure(Problem("Still putting the last card online."))); return }
        busy = true; step = "Putting it online…"
        let repo = Self.repo
        q.async {
            if !toPhone { self.hangUp() }
            defer { self.hangUp() }
            let r = Result { () throws -> Answer in
                let url = try link(repo)
                guard toPhone else { return Answer(url: url, phone: "") }
                let made = self.story(url, repo)
                if let (g, id, rest) = self.sending {
                    self.sending = nil; g.wait(); try? FileManager.default.removeItem(at: Self.film(id))
                    if case .failure(let e) = self.sent { throw Problem("The card's page didn't get online, so don't post the story yet. " + e.localizedDescription) }
                    self.q.async { try? rest() }
                }
                if let made { return made }
                self.say("Opening it on your iPhone…")
                return Answer(url: url, phone: self.openOnPhone(url + "#send") ? "opened" : "")
            }
            DispatchQueue.main.async {
                self.busy = false; self.step = ""
                if !toPhone, case .success(let a) = r { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(a.url, forType: .string) }
                if toPhone, case .success(var a) = r, a.phone.isEmpty, let u = URL(string: a.url + "#send"),
                   let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: [u]) {
                    NSApp.activate(ignoringOtherApps: true)
                    s.perform(withItems: [u]); a.phone = "airdrop"
                    done(.success(a)); return
                }
                done(r)
            }
        }
    }
    private var sending: (DispatchGroup, String, () throws -> Void)?, sent = Result<Void, Error>.success(())      // q, or beside it while q waits
    private static func film(_ id: String) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("card-\(id).mp4") }
    private func say(_ s: String) { DispatchQueue.main.async { self.step = s } }

    private static func base(_ repo: String) -> String {
        let p = repo.split(separator: "/").map { String($0) }, host = p[0].lowercased() + ".github.io"
        return p[1].lowercased() == host ? "https://" + host : "https://" + host + "/" + p[1]
    }
    private static func folder(_ repo: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mac Tweaks/card-links/" + repo.replacingOccurrences(of: "/", with: "-"), isDirectory: true)
    }

    // MARK: online
    private static func files(_ id: String) -> [String] { [id + ".html", "v/\(id).mp4", "v/\(id).jpg", "v/\(id)-c.jpg", "v/\(id)-p.mp4", "v/\(id).m4a"] }
    private func erase(_ id: String, _ repo: String) {
        for f in Self.files(id) { try? FileManager.default.removeItem(at: Self.folder(repo).appendingPathComponent(f)) }
    }
    private func write(_ card: Card, _ id: String, _ repo: String) throws {
        guard let t = Bundle.main.url(forResource: "card-page", withExtension: "html") else { throw Problem("The card page is missing from Mac Tweaks.") }
        let base = Self.base(repo), tall = card.live.tall ?? 1080
        let file = String(decoding: try JSONEncoder().encode(card.name + ".mp4"), as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
        let play = card.uri.range(of: #"^spotify:track:[A-Za-z0-9]{22}$"#, options: .regularExpression) != nil ? "https://open.spotify.com/track/" + card.uri.suffix(22) : ""
        let fill = ["title": card.title.isEmpty ? "Lyric card" : card.title, "artist": card.artist, "lines": card.lines, "name": card.name,
                    "song": play, "base": base, "page": base + "/" + id, "id": id, "tall": String(tall), "clip": String(tall * 2 / 3)]
        try Self.fill(String(contentsOf: t, encoding: .utf8), fill, raw: ["data": card.live.page(), "file": file])
            .write(to: Self.folder(repo).appendingPathComponent(id + ".html"), atomically: true, encoding: .utf8)
    }
    private func page(_ clip: Data, _ card: Card, _ repo: String) throws -> String {
        let fm = FileManager.default, dir = Self.folder(repo), root = dir.deletingLastPathComponent()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: dir.appendingPathComponent(".git").path) {
            try? fm.removeItem(at: dir)
            if (try? run(Self.gh!, ["api", "repos/\(repo)/pages", "-q", ".status"], root, 20)) == nil {
                guard (try? run(Self.gh!, ["api", "repos/\(repo)", "-q", ".id"], root, 20)) != nil else { throw Problem("Couldn't open the GitHub repo \(repo). Check its name, the internet connection and that gh is signed in.") }
                throw Problem("GitHub Pages is off for \(repo). Turn it on in the repo's Settings → Pages, then try again.")
            }
            try git(root, ["clone", "-q", "--depth", "1", "https://github.com/\(repo).git", dir.path], 60)
        }
        let v = dir.appendingPathComponent("v", isDirectory: true)
        try fm.createDirectory(at: v, withIntermediateDirectories: true)
        try? unstick(dir)
        // a card whose second part never came (Mac Tweaks was closed meanwhile). Only files with a preview beside them are cards of this app.
        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.range(of: #"^[a-z0-9]{6}\.html$"#, options: .regularExpression) != nil {
            let old = String(f.prefix(6))
            if waiting[old] == nil && fm.fileExists(atPath: v.appendingPathComponent(old + "-p.mp4").path) && !fm.fileExists(atPath: v.appendingPathComponent(old + ".m4a").path) { erase(old, repo) }
        }
        var id = ""
        repeat { id = String((0..<6).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! }) } while fm.fileExists(atPath: dir.appendingPathComponent(id + ".html").path)
        do {
            try clip.write(to: v.appendingPathComponent(id + "-p.mp4"))
            try card.live.still?.write(to: v.appendingPathComponent(id + ".jpg")); try card.live.cover?.write(to: v.appendingPathComponent(id + "-c.jpg"))
            try write(card, id, repo)
            let icon = dir.appendingPathComponent("icon.png")
            if !fm.fileExists(atPath: icon.path) { try Self.icon()?.write(to: icon) }
            // stands in for a card in the minute before GitHub shows it
            let lost = dir.appendingPathComponent("404.html"), now = try? String(contentsOf: lost, encoding: .utf8)
            if let w = Bundle.main.url(forResource: "card-wait", withExtension: "html"), now?.contains("raw.githubusercontent.com") ?? !fm.fileExists(atPath: lost.path) {
                try Self.fill(String(contentsOf: w, encoding: .utf8), ["repo": repo]).write(to: lost, atomically: true, encoding: .utf8)
            }
            let nojekyll = dir.appendingPathComponent(".nojekyll")
            if !fm.fileExists(atPath: nojekyll.path) { try Data().write(to: nojekyll) }
        } catch { erase(id, repo); throw error }
        return id
    }
    private func sound(_ data: Data, _ card: Card, _ id: String, _ repo: String, video: Bool) throws {
        let v = Self.folder(repo).appendingPathComponent("v"), full = v.appendingPathComponent(id + ".mp4")
        do {
            try data.write(to: full)
            try Self.sound(full, v.appendingPathComponent(id + ".m4a"))
            if !video { try FileManager.default.removeItem(at: full) }
            try write(card, id, repo)
            try push(repo, "Sound of card " + id)
        } catch { erase(id, repo); waiting[id] = nil; try? push(repo, "Failed card"); throw error }
    }
    private var me = ""     // q
    private func push(_ repo: String, _ message: String) throws {
        let dir = Self.folder(repo), owner = String(repo.prefix { $0 != "/" })
        if me.isEmpty { me = try run(Self.gh!, ["api", "user", "-q", #""\(.id)+\(.login)@users.noreply.github.com""#], dir, 20) }
        let who = ["-c", "user.name=" + owner, "-c", "user.email=" + me, "-c", "commit.gpgsign=false"]
        try git(dir, ["add", "-A"], 20)
        if !(try git(dir, ["status", "--porcelain"], 20)).isEmpty { try git(dir, who + ["commit", "-q", "-m", message], 20) }
        do { try git(dir, ["push", "-q", "origin", "HEAD"], 90) }
        catch {
            do { try git(dir, who + ["pull", "-q", "--rebase", "-X", "theirs"], 60) } catch { try? unstick(dir); throw error }   // in a rebase "theirs" is this Mac's side
            try git(dir, ["push", "-q", "origin", "HEAD"], 90)
        }
    }
    /// a pull that was cut off halfway would block every later card
    private func unstick(_ dir: URL) throws {
        if ["rebase-merge", "rebase-apply"].contains(where: { FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git/" + $0).path) }) { try git(dir, ["rebase", "--abort"], 20) }
    }
    // Messages reads the page the moment the link is pasted, so a link is handed over only once the page, its picture and its preview are really there.
    // The sound may still be on its way: the page then takes it straight from the repo.
    private func untilLive(_ base: String, _ id: String) throws {
        say("Waiting for the link to go live…")
        let url = base + "/" + id, end = Date().addingTimeInterval(150), t = String(Int(Date().timeIntervalSince1970))
        var left = [url, base + "/v/" + id + ".jpg", base + "/v/" + id + "-p.mp4"], n = 0
        if !FileManager.default.fileExists(atPath: Self.folder(Self.repo).appendingPathComponent("v/\(id)-p.mp4").path) { left.removeLast() }   // cards from before the preview
        while Date() < end {
            while let u = left.last, Self.live(u + "?" + t + String(n)) { left.removeLast() }
            if left.isEmpty { return }
            n += 1; Thread.sleep(forTimeInterval: 0.6)
        }
        throw Problem("It's uploaded, but GitHub is slow to show it. Try the link in a minute: " + url)
    }

    static func fill(_ t: String, _ v: [String: String], raw: [String: String] = [:]) -> String {
        // one pass over the page, so nothing inside a song title is ever read as a placeholder or as HTML
        var out = "", rest = Substring(t)
        while let a = rest.range(of: "{{"), let b = rest.range(of: "}}", range: a.upperBound..<rest.endIndex) {
            let key = String(rest[a.upperBound..<b.lowerBound])
            out += rest[..<a.lowerBound] + (raw[key] ?? escape(v[key] ?? ""))
            rest = rest[b.upperBound...]
        }
        return out + rest
    }
    static func escape(_ s: String) -> String {
        var o = ""
        for c in s.unicodeScalars.prefix(600) {
            switch c {
            case "&": o += "&amp;"; case "<": o += "&lt;"; case ">": o += "&gt;"; case "\"": o += "&quot;"; case "'": o += "&#39;"; case "\\": o += "&#92;"
            case _ where c.value < 32: o += " "
            default: o.unicodeScalars.append(c)
            }
        }
        return o
    }

    // the sung part by itself, small enough to be there the moment the page opens
    static func sound(_ full: URL, _ out: URL) throws {
        let wait = DispatchSemaphore(value: 0); var bad: Error?
        Task.detached {
            defer { wait.signal() }
            do {
                guard let ex = AVAssetExportSession(asset: AVURLAsset(url: full), presetName: AVAssetExportPresetAppleM4A) else { throw Problem("Couldn't read the card's sound.") }
                ex.shouldOptimizeForNetworkUse = true
                try await ex.export(to: out, as: .m4a)
            } catch { bad = error }
        }
        guard wait.wait(timeout: .now() + 60) == .success else { throw Problem("Reading the card's sound took too long.") }
        if let bad { throw bad }
    }
    private static func icon() -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 180, pixelsHigh: 180, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath).draw(in: NSRect(x: 0, y: 0, width: 180, height: 180))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private static func live(_ s: String) -> Bool {
        guard let u = URL(string: s) else { return false }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 6); r.httpMethod = "HEAD"
        let wait = DispatchSemaphore(value: 0); var ok = false
        URLSession.shared.dataTask(with: r) { _, res, _ in ok = (res as? HTTPURLResponse)?.statusCode == 200; wait.signal() }.resume()
        _ = wait.wait(timeout: .now() + 7)
        return ok
    }

    // MARK: the iPhone
    private static let storyScript = Bundle.main.url(forResource: "phonestory", withExtension: "py")
    static var stories: Bool { storyScript != nil && IPhoneAudio.python() != nil }
    // The script connects to the iPhone while Spotify still plays the lines (nothing shows on the phone yet), then waits for the card.
    // Closing its input tells it that there won't be one.
    private var call: (script: Process, put: Pipe, got: Pipe)?      // q
    private func dial(_ first: [String: Any] = ["wait": true]) -> (script: Process, put: Pipe, got: Pipe)? {
        guard let script = Self.storyScript, let python = IPhoneAudio.python(), let udid = UserDefaults.standard.string(forKey: "cardStoryPhone"), !udid.isEmpty else { return nil }
        let p = Process(), put = Pipe(), got = Pipe()
        p.executableURL = URL(fileURLWithPath: python); p.arguments = ["-I", "-B", script.path]
        p.standardInput = put; p.standardOutput = got; p.standardError = FileHandle.nullDevice
        _ = fcntl(put.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)      // a script that is gone already must not take Mac Tweaks with it
        do { try p.run() } catch { return nil }
        return Self.hand(first.merging(["udid": udid]) { $1 }, to: put) ? (p, put, got) : nil
    }
    private static func hand(_ o: [String: Any], to put: Pipe) -> Bool {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return false }
        return (try? put.fileHandleForWriting.write(contentsOf: d + [10])) != nil
    }
    private func hangUp() {
        guard let c = call else { return }
        call = nil; try? c.put.fileHandleForWriting.close()
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if c.script.isRunning { c.script.terminate() } }
    }
    /// Only in the owner's own copy (Personal/story): makes the Instagram story on his iPhone, link sticker included, up to the button that posts it.
    private func story(_ url: String, _ repo: String) -> Answer? {
        let d = UserDefaults.standard, id = url.split(separator: "/").last.map { String($0) } ?? ""
        guard Self.stories else { return nil }
        let page = (try? String(contentsOf: Self.folder(repo).appendingPathComponent(id + ".html"), encoding: .utf8)) ?? ""
        var words: [String] = []
        if let a = page.range(of: "type=\"application/json\">"), let b = page.range(of: "</script>", range: a.upperBound..<page.endIndex),
           let live = try? JSONSerialization.jsonObject(with: Data(page[a.upperBound..<b.lowerBound].utf8)) as? [String: Any], let lines = live["lines"] as? [String] {
            words = lines.flatMap { $0.split(separator: " ").map { String($0) } }
        }
        if (d.string(forKey: "cardStoryPhone") ?? "").isEmpty {
            say("Looking for your iPhone…")
            guard let udid = Self.phones().compactMap({ $0["udid"] as? String }).first else { return nil }
            d.set(udid, forKey: "cardStoryPhone")
        }
        guard let video = [Self.film(id), Self.folder(repo).appendingPathComponent("v/\(id).mp4")].first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        let job: [String: Any] = ["url": url, "video": video.path, "text": "Tap to play the lyrics", "words": Array(words.prefix(60))]
        if call.map({ !$0.script.isRunning || !Self.hand(job, to: $0.put) }) ?? true {
            hangUp(); call = dial(job)      // nothing is connected yet: the job goes along at once
        }
        guard let (p, put, got) = call else { return nil }
        call = nil; try? put.fileHandleForWriting.close()
        let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 170, execute: stop)
        var rest = Data(), error = "The iPhone didn't answer."
        while case let d = got.fileHandleForReading.availableData, !d.isEmpty {
            rest += d
            while let n = rest.firstIndex(of: 10) {
                let o = (try? JSONSerialization.jsonObject(with: rest[rest.startIndex..<n])) as? [String: Any] ?? [:]
                rest = Data(rest[(n + 1)...])
                if let s = o["step"] as? String { say(s) }
                if let e = o["error"] as? String { error = e }
                if o["done"] as? Bool == true { error = ""; mtlog("card story: \(o["took"] as? String ?? "done")") }
            }
        }
        p.waitUntilExit(); stop.cancel()
        if error.isEmpty { return Answer(url: url, phone: "story") }
        mtlog("card story: \(error)")
        return Answer(url: url, phone: "failed", note: error)
    }
    private static func phones() -> [[String: Any]] {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("mactweaks-devices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun"), FileManager.default.fileExists(atPath: "/Applications/Xcode.app"),
              (try? run("/usr/bin/xcrun", ["devicectl", "list", "devices", "-q", "-t", "8", "-j", out.path], nil, 12)) != nil,
              let o = try? JSONSerialization.jsonObject(with: Data(contentsOf: out)) as? [String: Any],
              let all = (o["result"] as? [String: Any])?["devices"] as? [[String: Any]] else { return [] }
        return all.compactMap { d in
            let hw = d["hardwareProperties"] as? [String: Any], link = d["connectionProperties"] as? [String: Any]
            guard hw?["deviceType"] as? String == "iPhone", hw?["reality"] as? String == "physical", link?["pairingState"] as? String == "paired", let id = d["identifier"] as? String else { return nil }
            return ["id": id, "udid": hw?["udid"] as? String ?? ""]
        }
    }
    // An iPhone paired with Xcode opens the page by itself. Any other gets it through AirDrop, which opens it too.
    private func openOnPhone(_ url: String) -> Bool {
        for d in Self.phones() {
            let id = d["id"] as? String ?? ""
            // a locked iPhone opens nothing: give him a moment to pick it up
            let end = Date().addingTimeInterval(25)
            var open = false
            while !open && Date() < end {
                guard let s = try? Self.run("/usr/bin/xcrun", ["devicectl", "device", "info", "lockState", "-q", "-t", "8", "-d", id, "-j", "-"], nil, 12) else { break }
                open = s.range(of: #""passcodeRequired"\s*:\s*false"#, options: .regularExpression) != nil
                if !open { say("Unlock your iPhone…"); Thread.sleep(forTimeInterval: 0.8) }
            }
            guard open else { continue }
            say("Opening it on your iPhone…")
            if (try? Self.run("/usr/bin/xcrun", ["devicectl", "device", "process", "launch", "-q", "-t", "20", "-d", id, "--payload-url", url, "com.apple.mobilesafari"], nil, 24)) != nil { return true }
        }
        return false
    }

    // MARK: tools
    @discardableResult private func git(_ dir: URL, _ args: [String], _ limit: TimeInterval) throws -> String {
        try run("/usr/bin/git", ["-c", "http.postBuffer=200000000", "-c", "credential.helper=", "-c", "credential.helper=!'\(Self.gh!)' auth git-credential"] + args, dir, limit)
    }
    private func run(_ tool: String, _ args: [String], _ dir: URL, _ limit: TimeInterval) throws -> String { try Self.run(tool, args, dir, limit) }
    @discardableResult private static func run(_ tool: String, _ args: [String], _ dir: URL?, _ limit: TimeInterval) throws -> String {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; if let dir { p.currentDirectoryURL = dir }
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"; env["TZ"] = "UTC"; env["PATH"] = "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"
        p.environment = env; p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        var a = Data(), b = Data(); let group = DispatchGroup()
        try p.run()
        for (pipe, keep) in [(out, { a = $0 }), (err, { b = $0 })] as [(Pipe, (Data) -> Void)] {
            group.enter(); DispatchQueue.global().async { keep(pipe.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        }
        let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: stop)
        p.waitUntilExit(); stop.cancel(); group.wait()
        guard p.terminationStatus == 0 else {
            let why = String(decoding: b, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            mtlog("card link: \(URL(fileURLWithPath: tool).lastPathComponent) \(args.first ?? "") failed: \(why.suffix(300))")
            throw Problem("Couldn't put the card online. Check the internet connection and try again.")
        }
        return String(decoding: a, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
