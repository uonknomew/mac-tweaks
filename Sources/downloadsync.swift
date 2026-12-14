import Foundation
import CoreServices

// MARK: - Downloads → iCloud Drive/Downloads (ONE WAY since 2026-11-11)
// macOS only syncs Desktop and Documents. This mirrors ~/Downloads into iCloud Drive/Downloads so the files can be reached
// from the phone. Nothing is ever copied back onto this Mac: iCloud-only items are left alone, local adds/changes/renames/
// moves/deletes are mirrored into iCloud (iCloud copies of removed items go to iCloud's Trash).
// - copies are APFS clones (same disk), so the mirror costs no extra space on this Mac
// - a new or changed Mac file replaces the iCloud one; if the iCloud one is not what we put there, it goes to Trash first
// - a file deleted on the Mac goes to iCloud's Trash, but only if it had been synced before (state file), never on the
//   first run, and not at all when nearly everything vanished at once
// - files still being written (≤ 8 s old, .download/.crdownload/.part) wait for the next pass
final class DownloadsSync {
    let local: URL, cloud: URL, stateURL: URL
    var trash: (URL) throws -> Void = { try DownloadsSync.moveToTrash($0) }

    // FileManager.trashItem refuses some iCloud Drive files ("no permission", error 513) even though Finder can trash
    // them: Finder moves them into iCloud's own Trash (~/Library/Mobile Documents/.Trash). Do the same as a fallback.
    static func moveToTrash(_ u: URL) throws {
        do { try FileManager.default.trashItem(at: u, resultingItemURL: nil); return } catch {
            let mobile = NSHomeDirectory() + "/Library/Mobile Documents/"
            guard u.path.hasPrefix(mobile) else { throw error }
            let dir = URL(fileURLWithPath: mobile + ".Trash")
            var moveErr: Error?, coordErr: NSError?
            NSFileCoordinator().coordinate(writingItemAt: u, options: .forMoving, error: &coordErr) { src in
                let fm = FileManager.default, base = u.deletingPathExtension().lastPathComponent, ext = u.pathExtension
                var dst = dir.appendingPathComponent(u.lastPathComponent), n = 1
                while fm.fileExists(atPath: dst.path) { n += 1; dst = dir.appendingPathComponent("\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)")) }
                do { try fm.moveItem(at: src, to: dst) } catch { moveErr = error }
            }
            if let e = coordErr ?? moveErr { throw e }
        }
    }

    init(local: URL? = nil, cloud: URL? = nil, state: URL? = nil) {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        self.local = local ?? home.appendingPathComponent("Downloads")
        self.cloud = cloud ?? home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Downloads")
        let d = home.appendingPathComponent("Library/Application Support/Mac Tweaks")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        self.stateURL = state ?? d.appendingPathComponent("downloads-sync.json")
    }
    let q = DispatchQueue(label: "mactweaks.downloadsync", qos: .utility)
    var stream: FSEventStreamRef?
    var timer: DispatchSourceTimer?
    var pending = false
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "downloadsSync") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "downloadsSync"); newValue ? start() : stop() }
    }
    var lastSummary = "not run yet"

    struct Item: Codable { var dir: Bool; var size: Int64; var mtime: Double }

    func start() {
        guard enabled, stream == nil else { return }
        // never invent the iCloud Drive folder: without it nothing would reach the phone
        guard FileManager.default.fileExists(atPath: cloud.deletingLastPathComponent().path) else { lastSummary = "Turn on iCloud Drive, then switch this on again"; return }
        try? FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        let me = Unmanaged.passUnretained(self).toOpaque()
        var ctx = FSEventStreamContext(version: 0, info: me, retain: nil, release: nil, copyDescription: nil)
        let paths = [local.path, cloud.path] as CFArray
        if let s = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            Unmanaged<DownloadsSync>.fromOpaque(info!).takeUnretainedValue().schedule()
        }, &ctx, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 3.0, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) {
            FSEventStreamSetDispatchQueue(s, q)
            FSEventStreamStart(s)
            stream = s
        }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 5, repeating: 120)       // catch-up pass (iCloud changes from other devices, skipped files)
        t.setEventHandler { [weak self] in self?.run() }
        t.resume()
        timer = t
    }

    func stop() {
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil }
        timer?.cancel(); timer = nil
    }

    func schedule() {
        if pending { return }
        pending = true
        q.asyncAfter(deadline: .now() + 2) { [weak self] in self?.pending = false; self?.run() }
    }

    // MARK: one pass
    func run() {
        guard enabled else { return }
        guard let L = scan(local), let C = scan(cloud) else { lastSummary = "A folder could not be read"; mtlog("dlsync: a folder is unreadable, skipped (no changes made)"); return }
        let known: [String: Item] = (try? JSONDecoder().decode([String: Item].self, from: Data(contentsOf: stateURL))) ?? [:]
        let firstRun = !FileManager.default.fileExists(atPath: stateURL.path)
        let now = Date().timeIntervalSince1970
        var copied = 0, trashed = 0, waiting = 0, failed = 0

        // deletions first (planned, capped): something that was synced and is now gone on one side
        var toTrash: [URL] = []
        if !firstRun {
            for (rel, _) in known {
                let inL = L[rel] != nil, inC = C[rel] != nil
                if !inL && inC { toTrash.append(cloud.appendingPathComponent(rel)) }   // removed/renamed here → remove there
            }
        }
        // a folder deleted on one side: trash only the folder itself, not every file in it one by one
        toTrash = toTrash.filter { u in !toTrash.contains { $0 != u && u.path.hasPrefix($0.path + "/") } }
        // safety net: a regroup of Downloads legitimately removes many old names, but a Downloads that suddenly lost almost
        // everything (unmounted / emptied by mistake) must not empty iCloud too
        if toTrash.count > 2000 || (toTrash.count > 100 && toTrash.count * 10 > known.count * 9) {
            mtlog("dlsync: \(toTrash.count) deletions planned — over the safety cap, nothing deleted")
            toTrash = []
        }
        var gone = Set<String>(), failedDel = Set<String>()
        for u in toTrash {
            let isLocal = u.path.hasPrefix(local.path + "/")
            let rel = String(u.path.dropFirst((isLocal ? local.path : cloud.path).count + 1))
            do { try trash(u); trashed += 1; gone.insert(rel); mtlog("dlsync: trashed \(isLocal ? "Mac" : "iCloud") \(rel)") }
            catch { failed += 1; failedDel.insert(rel); mtlog("dlsync: trash failed \(rel): \(error.localizedDescription)") }
        }
        func underGone(_ rel: String) -> Bool { gone.contains { rel == $0 || rel.hasPrefix($0 + "/") } }
        func underFailed(_ rel: String) -> Bool { failedDel.contains { rel == $0 || rel.hasPrefix($0 + "/") } }

        // copies: new on one side, or changed (newer wins); folders first (sorted paths put parents before children)
        let all = Set(L.keys).union(C.keys).sorted()
        var synced: [String: Item] = [:]
        for rel in all where !underGone(rel) {
            let l = L[rel], c = C[rel]
            if let l = l, let c = c {
                if l.dir || c.dir || (l.size == c.size && abs(l.mtime - c.mtime) < 2) { synced[rel] = l; continue }
                let fromLocal = true                                  // one way: the Mac copy always wins
                let it = l
                // not copied this pass: keep remembering what we put there, or next pass would mistake it for a stranger's file
                if now - it.mtime < 8 { waiting += 1; synced[rel] = known[rel]; continue }
                // replacing our own earlier copy is fine; anything else under that name is someone's file: keep it in Trash
                let ours = known[rel].map { !$0.dir && $0.size == c.size && abs($0.mtime - c.mtime) < 2 } ?? false
                if !ours {
                    do { try trash(cloud.appendingPathComponent(rel)); trashed += 1; mtlog("dlsync: kept the old iCloud \(rel) in Trash") }
                    catch { failed += 1; mtlog("dlsync: left iCloud \(rel) alone, could not trash it: \(error.localizedDescription)"); continue }
                }
                if copy(rel, fromLocal: fromLocal) { copied += 1; synced[rel] = it } else { failed += 1; synced[rel] = known[rel] }
                continue
            }
            // a deletion that failed: keep it in the state so the next pass retries the delete (dropping it made the next
            // pass see a "new" file and copy it straight back). Capped deletions are dropped on purpose: the next pass
            // copies those files back, the safety net for a side that suddenly lost lots of files.
            if let k = known[rel], !firstRun, underFailed(rel) { synced[rel] = k; continue }
            if known[rel] != nil && !firstRun { continue }
            if l == nil { continue }                                  // iCloud-only item: never brought onto this Mac
            let fromLocal = true
            let it = (l ?? c)!
            if it.dir {
                try? FileManager.default.createDirectory(at: (fromLocal ? cloud : local).appendingPathComponent(rel), withIntermediateDirectories: true)
                synced[rel] = it
                continue
            }
            if now - it.mtime < 8 { waiting += 1; continue }
            // the iCloud disk ignores case: "report.txt" there is in the way of "Report.txt" here
            let there = cloud.appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: there.path) {
                do { try trash(there); trashed += 1; mtlog("dlsync: kept the old iCloud \(rel) in Trash") }
                catch { failed += 1; continue }
            }
            if copy(rel, fromLocal: fromLocal) { copied += 1; synced[rel] = it } else { failed += 1 }
        }
        if let d = try? JSONEncoder().encode(synced) { try? d.write(to: stateURL, options: .atomic) }
        lastSummary = "\(synced.count) items in sync" + (waiting > 0 ? ", \(waiting) waiting" : "") + (failed > 0 ? ", \(failed) failed" : "")
        if copied + trashed + failed > 0 { mtlog("dlsync: copied \(copied), trashed \(trashed), waiting \(waiting), failed \(failed), \(synced.count) in sync") }
    }

    // clone (or copy) via a hidden temp name, then rename into place, so half-written files are never seen or uploaded
    func copy(_ rel: String, fromLocal: Bool) -> Bool {
        let src = (fromLocal ? local : cloud).appendingPathComponent(rel)
        let dst = (fromLocal ? cloud : local).appendingPathComponent(rel)
        let fm = FileManager.default
        if !fromLocal {
            // an iCloud file not on this Mac yet: ask for it and pick it up on a later pass
            let v = try? src.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if let st = v?.ubiquitousItemDownloadingStatus, st != .current {
                try? fm.startDownloadingUbiquitousItem(at: src)
                return false
            }
        }
        try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).mtsync")
        try? fm.removeItem(at: tmp)
        let r = copyfile(src.path, tmp.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE))
        if r != 0 { mtlog("dlsync: copy failed \(rel) errno \(errno)"); try? fm.removeItem(at: tmp); return false }
        if rename(tmp.path, dst.path) != 0 { mtlog("dlsync: rename failed \(rel) errno \(errno)"); try? fm.removeItem(at: tmp); return false }
        return true
    }

    // every file and folder below root (relative path → size/mtime); nil if the folder can't be read at all
    func scan(_ root: URL) -> [String: Item]? {
        let fm = FileManager.default
        guard (try? fm.contentsOfDirectory(atPath: root.path)) != nil else { return nil }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        var out: [String: Item] = [:]
        let skipExt: Set<String> = ["download", "crdownload", "part", "partial", "tmp", "ytdl", "icloud"]
        let base = root.path.count + 1
        for case let u as URL in en {
            let name = u.lastPathComponent
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { continue }
            if skipExt.contains(u.pathExtension.lowercased()) || name.hasSuffix(".mtsync") {
                // Safari's .download is a folder: don't walk into it. (skipDescendants on a plain file would wrongly skip
                // the NEXT folder's contents)
                if v.isDirectory == true { en.skipDescendants() }
                continue
            }
            let rel = String(u.path.dropFirst(base))
            let mt = v.contentModificationDate?.timeIntervalSince1970 ?? 0
            if v.isDirectory == true && v.isPackage != true {
                out[rel] = Item(dir: true, size: 0, mtime: mt)
            } else if v.isDirectory != true {
                out[rel] = Item(dir: false, size: Int64(v.fileSize ?? 0), mtime: mt)
            }
            // packages (.app, .pkg bundles, Photos libraries) are walked file by file like folders
            if v.isPackage == true { out[rel] = Item(dir: true, size: 0, mtime: mt) }
        }
        return out
    }
}
