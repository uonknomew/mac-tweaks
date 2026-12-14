import Cocoa
import CoreServices

// MARK: - Clean up after uninstalled apps
// When an app is moved to the Trash (or vanishes from /Applications, e.g. deleted from Launchpad), its leftovers in
// ~/Library (preferences, caches, Application Support, saved state, logs, launch agents …) go to the Trash too, quietly.
// Same leftover rules as the App Permissions app. Safety:
// - waits 30 s, then does nothing if the same bundle ID is still installed anywhere or running (updaters often trash the old copy)
// - never Apple's apps; bundle IDs must look like real reverse-DNS IDs; name-based folders only for names of 4+ characters
// - Containers / Group Containers only when Mac Tweaks has Full Disk Access (otherwise macOS would pop a permission prompt)
// - at most 40 items per app, everything goes to the Trash (Put Back works)
final class AppJanitor {
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "appJanitor") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "appJanitor") }
    }
    var status = "watching"
    let q = DispatchQueue(label: "mactweaks.janitor", qos: .utility)
    var stream: FSEventStreamRef?
    let home = NSHomeDirectory()
    var trashDir: String { home + "/.Trash" }
    var appDirs: [String] { ["/Applications", home + "/Applications"] }
    var known: [String: (id: String, name: String)] = [:]      // app path → bundle id / name
    var seenInTrash: Set<String> = []
    var pending: Set<String> = []
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    func start() {
        q.async {
            self.known = self.scanApps()
            self.seenInTrash = Set(self.trashedApps())
            self.watch()
        }
    }

    // MARK: watching
    func watch() {
        let me = Unmanaged.passUnretained(self).toOpaque()
        var ctx = FSEventStreamContext(version: 0, info: me, retain: nil, release: nil, copyDescription: nil)
        let paths = ([trashDir] + appDirs) as CFArray
        guard let s = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            Unmanaged<AppJanitor>.fromOpaque(info!).takeUnretainedValue().changed()
        }, &ctx, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        FSEventStreamSetDispatchQueue(s, q)
        FSEventStreamStart(s)
        stream = s
    }

    func changed() {
        guard enabled else { known = scanApps(); return }
        // apps newly in the Trash
        let now = Set(trashedApps())
        for p in now.subtracting(seenInTrash) {
            if let info = bundleInfo(p) { consider(info.id, info.name, from: "Trash") }
        }
        seenInTrash = now
        // apps gone from /Applications without passing through the Trash (Launchpad, rm, App Store)
        let fresh = scanApps()
        for (path, info) in known where fresh[path] == nil && !now.contains(where: { bundleInfo($0)?.id == info.id }) {
            consider(info.id, info.name, from: "Applications")
        }
        known = fresh
    }

    func consider(_ id: String, _ name: String, from: String) {
        guard !pending.contains(id) else { return }
        pending.insert(id)
        mtlog("janitor: \(name) (\(id)) left \(from); checking in 30 s")
        q.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self else { return }
            self.pending.remove(id)
            self.cleanUp(id, name)
        }
    }

    // MARK: the cleanup
    func cleanUp(_ id: String, _ name: String) {
        guard enabled else { return }
        guard safeID(id) else { mtlog("janitor: skipped \(id) (system or unusual id)"); return }
        let fm = FileManager.default
        let lsCopies = (LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL]) ?? []
        let stillThere = scanApps().values.contains { $0.id == id }
            || NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == id }
            || lsCopies.contains { !$0.path.contains("/.Trash/") && fm.fileExists(atPath: $0.path) }
        if stillThere { mtlog("janitor: \(name) is still installed (update?), leaving its files"); return }
        let files = leftovers(id, name)
        guard !files.isEmpty else { status = "\(name): nothing left behind"; mtlog("janitor: \(name): no leftovers"); return }
        guard files.count <= 40 else { mtlog("janitor: \(name): \(files.count) items is too many, skipped"); status = "\(name): skipped (too many files)"; return }
        var moved = 0
        for f in files {
            if f.contains("/LaunchAgents/") {
                let label = (URL(fileURLWithPath: f).deletingPathExtension().lastPathComponent)
                _ = Process.launchedProcess(launchPath: "/bin/launchctl", arguments: ["bootout", "gui/\(getuid())/\(label)"])
            }
            do { try trash(URL(fileURLWithPath: f)); moved += 1 } catch { mtlog("janitor: couldn't trash \(f): \(error.localizedDescription)") }
        }
        status = "\(name): \(moved) leftover\(moved == 1 ? "" : "s") moved to the Trash"
        mtlog("janitor: \(name): moved \(moved)/\(files.count) leftovers to the Trash: \(files.map { $0.replacingOccurrences(of: home, with: "~") })")
    }

    func safeID(_ id: String) -> Bool {
        let parts = id.split(separator: ".")
        return parts.count >= 3 && id.count >= 8 && !id.hasPrefix("com.apple.") && !id.contains("/") && !id.contains("..")
    }

    // Folders macOS or a vendor shares between several things: never one app's own leftovers.
    static let sharedFolders: Set<String> = ["apple", "adobe", "google", "microsoft", "mozilla", "jetbrains", "bravesoftware",
        "accounts", "addressbook", "animoji", "assistant", "calendar", "callhistorydb", "callhistorytransactions", "clouddocs",
        "contacts", "crashreporter", "diagnosticreports", "differentialprivacy", "dock", "fileprovider", "icdd", "icloud",
        "knowledge", "mail", "messages", "mobilesync", "music", "notes", "photos", "safari", "siri", "syncservices"]

    /// The name comes from the app's own Info.plist, so it is used in a path only when it is one plain folder name
    /// (a "/" or a leading "." could point anywhere) that isn't shared.
    func ownFolderName(_ name: String) -> Bool {
        let n = name.lowercased()
        return !n.contains("/") && !n.hasPrefix(".") && !n.hasPrefix("com.apple.") && !AppJanitor.sharedFolders.contains(n)
            && !n.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    var hasFullDiskAccess: Bool { FileManager.default.isReadableFile(atPath: home + "/Library/Application Support/com.apple.TCC/TCC.db") }

    func leftovers(_ id: String, _ name: String) -> [String] {
        let h = home + "/Library/", fm = FileManager.default
        var c = ["Preferences/\(id).plist", "Application Support/\(id)", "Caches/\(id)", "HTTPStorages/\(id)", "HTTPStorages/\(id).binarycookies",
                 "Saved Application State/\(id).savedState", "WebKit/\(id)", "Cookies/\(id).binarycookies", "Logs/\(id)",
                 "Application Scripts/\(id)", "Caches/com.crashlytics.data/\(id)"]
        if hasFullDiskAccess { c.append("Containers/\(id)") }
        // name-based folders: only distinctive names, and never one another installed app also uses
        let others = Set(scanApps().values.map { $0.name.lowercased() })
        if name.count >= 4, name != id, ownFolderName(name), !others.contains(name.lowercased()) { c += ["Application Support/\(name)", "Logs/\(name)", "Caches/\(name)"] }
        var found = c.map { h + $0 }.filter { var d: ObjCBool = false; return fm.fileExists(atPath: $0, isDirectory: &d) }
        var dirs = ["LaunchAgents"]
        if hasFullDiskAccess { dirs.append("Group Containers") }
        for dir in dirs {
            for f in (try? fm.contentsOfDirectory(atPath: h + dir)) ?? [] where f == id || f.hasPrefix(id + ".") || f.hasSuffix("." + id) {
                found.append(h + dir + "/" + f)
            }
        }
        // never follow a symlink out of ~/Library
        found = found.filter { (try? fm.destinationOfSymbolicLink(atPath: $0)) == nil }
        return Array(Set(found)).sorted()
    }

    // MARK: apps
    func scanApps() -> [String: (id: String, name: String)] {
        var out: [String: (id: String, name: String)] = [:]
        let fm = FileManager.default
        for d in appDirs {
            for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] {
                let p = d + "/" + f
                if f.hasSuffix(".app") { if let i = bundleInfo(p) { out[p] = i } }
                else if !f.hasPrefix("."), (try? fm.attributesOfItem(atPath: p)[.type] as? FileAttributeType) == .typeDirectory {
                    for g in (try? fm.contentsOfDirectory(atPath: p)) ?? [] where g.hasSuffix(".app") {
                        if let i = bundleInfo(p + "/" + g) { out[p + "/" + g] = i }
                    }
                }
            }
        }
        return out
    }

    func trashedApps() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: trashDir)) ?? []).filter { $0.hasSuffix(".app") }.map { trashDir + "/" + $0 }
    }

    func bundleInfo(_ path: String) -> (id: String, name: String)? {
        guard let d = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"), let id = d["CFBundleIdentifier"] as? String else { return nil }
        let name = (d["CFBundleName"] as? String) ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return (id, name)
    }
}
