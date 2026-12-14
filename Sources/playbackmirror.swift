import AppKit

final class PlaybackMirror {
    private var service: Process?
    private var input: Pipe?
    private var observer: NSObjectProtocol?
    private(set) var status = "Off"
    var enabled: Bool {
        get { Feature.on("playbackMirror") }
        set { Feature.set("playbackMirror", newValue); if newValue { start() } else { stop() } }
    }
    func start() {
        guard enabled, service == nil else { return }
        guard let file = Bundle.main.path(forResource: "mirror", ofType: "py") else { status = "Missing mirror service"; return }
        // without developer tools /usr/bin/python3 is only a stub that opens Apple's install dialog
        guard ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/var/db/xcode_select_link/usr/bin/python3", "/Library/Developer/CommandLineTools/usr/bin/python3"]
            .contains(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { status = "Needs Python 3 (Xcode command line tools)"; return }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: ["/opt/homebrew/bin/python3","/usr/local/bin/python3","/usr/bin/python3"].first(where: { FileManager.default.isExecutableFile(atPath:$0) }) ?? "/usr/bin/python3")
        p.arguments = ["-I","-B",file,"--managed"]
        p.standardInput = pipe
        p.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                guard let self, self.service === task else { return }
                self.stop()
                self.status = "Mirror stopped. Check Automation permissions or an existing mirror."
            }
        }
        do { try p.run() } catch { status = "Could not start mirror"; return }
        service = p; input = pipe; status = "Matching tracks"
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            self?.activate((note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier)
        }
        activate(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        refresh()
    }
    private func activate(_ bundle: String?) {
        guard let key = ["com.spotify.client":"Spotify","com.apple.Music":"Apple Music"][bundle ?? ""], service?.isRunning == true else { return }
        do { try input?.fileHandleForWriting.write(contentsOf:Data((key+"\n").utf8)) } catch { status = "Mirror unavailable" }
    }
    private func refresh() {
        guard let p = service, p.isRunning else { return }
        let file = NSHomeDirectory() + "/Library/Application Support/Playback Mirror/status.txt"
        if let message = try? String(contentsOfFile:file,encoding:.utf8) { status = message }
        DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self] in if self?.service === p { self?.refresh() } }
    }
    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        try? input?.fileHandleForWriting.close()
        input = nil; service = nil; status = "Off"
    }
}
