import Cocoa

/// Uses individual macOS switches, so Timer and Notification Center remain native.
/// Recovery ownership is saved before changing any persistent system switch.
final class NativeVisibility {
    private let store: any TrackedApplicationsStore
    private let directory: URL
    init(store: any TrackedApplicationsStore = SystemTrackedApplicationsStore(), directory: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Valance", isDirectory: true)) {
        self.store = store; self.directory = directory
    }
    private var journal: URL { directory.appendingPathComponent("native-visibility-owned.plist") }
    private(set) var lastError: String?

    private func owned() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: journal.path) else { return [] }
        let data = try Data(contentsOf: journal)
        return Set(try PropertyListDecoder().decode([String].self, from: data))
    }

    private func save(_ owners: Set<String>) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try PropertyListEncoder().encode(owners.sorted())
        try data.write(to: journal, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
    }

    /// Which of these apps Valance really holds hidden right now (owned switches). An app macOS already hides itself is not one.
    func heldHidden(among ids: Set<String>) -> Set<String> {
        guard let document = try? TrackedApplicationsDocument(data: store.read()), let own = try? owned() else { return [] }
        return ids.filter { id in (try? document.owner(for: id)).flatMap { $0 }.map(own.contains) ?? false }
    }

    func recover() throws {
        try setHidden([])
    }

    func setHidden(_ bundleIDs: Set<String>) throws {
        do {
            let document = try TrackedApplicationsDocument(data: store.read())
            let states = try document.states()
            let previous = try owned()
            var desired = Set<String>()
            for id in bundleIDs {
                // An app on the list that macOS has no switch for (uninstalled, or never put an icon in the bar) is
                // skipped: it has nothing to hide, and failing the whole update for it left every app showing.
                guard let owner = try document.owner(for: id) else {
                    vlog("native visibility: skipping \(id), macOS has no menu-bar switch for it")
                    continue
                }
                desired.insert(owner)
            }
            // Never change a system owner or the timer, even if a malformed preference includes it.
            guard desired.allSatisfy({ !$0.hasPrefix("com.apple.") && $0 != (Bundle.main.bundleIdentifier ?? "com.uonknomew.mactweaks") }) else {
                throw NSError(domain: "Valance", code: 2, userInfo: [NSLocalizedDescriptionKey: "A system menu-bar item cannot be hidden by this backend."])
            }
            let newlyOwned = Set(desired.filter { states[$0] == true })
            let next = newlyOwned.union(previous.intersection(desired))
            var changes: [String: Bool] = [:]
            for id in previous.subtracting(desired) where states[id] == false { changes[id] = true }
            for id in desired where states[id] == true { changes[id] = false }
            if !changes.isEmpty {
                try save(previous.union(newlyOwned))
                try store.write(document.settingAllowed(changes))
                let verified = try TrackedApplicationsDocument(data: store.read()).states()
                guard changes.allSatisfy({ verified[$0.key] == $0.value }) else {
                    throw NSError(domain: "Valance", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not verify menu-bar visibility. Restart Mac Tweaks to restore the switches."])
                }
            }
            try save(next)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            vlog("native visibility: \(error.localizedDescription)")
            throw error
        }
    }
}
