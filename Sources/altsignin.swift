import Cocoa
import CryptoKit
import LocalAuthentication
import Security

// MARK: - Touch ID for AltServer's Apple ID box
// AltServer asks for the Apple ID password every time and never saves it. When its "Please enter your Apple ID and
// password" box appears, this asks for Touch ID, fills the saved Apple ID into the box and presses Install.
// The first time it offers to save the Apple ID once (pick it from Passwords or type it); it lives in the login keychain
// (service below), sealed: the password is encrypted to a Secure Enclave key that only works after Touch ID / the Mac
// password, so reading the keychain item gives nothing usable. Cancel Touch ID and the box is left for typing.
final class AltSignIn {
    static let service = "Mac Tweaks AltServer Apple ID"
    /// kSecAttrGeneric of a sealed item. Items saved before sealing hold the plain password and are resealed at launch.
    static let sealedMarker = Data("sealed-v1".utf8)
    /// What a sealed item stores: the Secure Enclave key (an encrypted blob only this Mac's Secure Enclave can use),
    /// the one-off public key the password was encrypted with, and the AES-GCM box.
    struct Sealed: Codable { let key: Data; let ephemeral: Data; let box: Data }
    let bundle = "com.rileytestut.AltServer"
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "altSignIn") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "altSignIn") }
    }
    var observer: AXObserver?
    var watchedPID: pid_t = 0
    var handled: [AXUIElement] = []
    var busy = false
    var status = "waiting for AltServer"
    // tests swap these out. Hands back the evaluated context, which then opens the sealed password without a second prompt.
    var authenticate: (_ done: @escaping (LAContext?) -> Void) -> Void = { done in
        let ctx = LAContext()
        ctx.localizedFallbackTitle = "Use Password"
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "sign in to AltServer with your Apple ID") { ok, _ in
            DispatchQueue.main.async { done(ok ? ctx : nil) }
        }
    }
    var targetBundle: String?

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.attach() }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.attach() }
        attach()
        resealOldItem()
    }

    /// An item saved before sealing holds the plain password: seal it now. Sealing only uses the Secure Enclave key's
    /// public half, so this asks for nothing.
    func resealOldItem() {
        guard SecureEnclave.isAvailable else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // look at the marker first; the item's contents are only read when it is still the old plain kind
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AltSignIn.service,
                                    kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let attrs = out as? [String: Any],
                  (attrs[kSecAttrGeneric as String] as? Data) != AltSignIn.sealedMarker else { return }
            guard let self, let old = self.copyItem(), old.generic != AltSignIn.sealedMarker,
                  let pw = String(data: old.data, encoding: .utf8) else { return }
            DispatchQueue.main.async { self.save(email: old.account, password: pw); mtlog("altsignin: resealed the saved Apple ID") }
        }
    }

    // follow AltServer's process: an observer for new windows (its sign-in box is an alert window)
    func attach() {
        let b = targetBundle ?? bundle
        let pid = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == b }?.processIdentifier ?? 0
        if pid == watchedPID { return }
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        observer = nil; watchedPID = pid; handled = []
        guard pid != 0 else { return }
        var o: AXObserver?
        let cb: AXObserverCallback = { _, el, _, info in
            Unmanaged<AltSignIn>.fromOpaque(info!).takeUnretainedValue().check(el)
        }
        guard AXObserverCreate(pid, cb, &o) == .success, let o else { return }
        let app = AXUIElementCreateApplication(pid)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for n in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] { AXObserverAddNotification(o, app, n as CFString, me) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode)
        observer = o
    }

    // MARK: the box
    struct Box { let window: AXUIElement; let email: AXUIElement?; let password: AXUIElement; let install: AXUIElement? }

    func check(_ el: AXUIElement) {
        guard enabled, !busy else { return }
        var win = el
        if role(el) != kAXWindowRole as String, let w: AXUIElement = attr(el, kAXWindowAttribute) { win = w }
        // the alert can take a moment to fill in its fields
        for delay in [0.05, 0.3, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.busy, !self.handled.contains(where: { CFEqual($0, win) }), let box = self.find(win) else { return }
                self.handled.append(win)
                self.fill(box)
            }
        }
    }

    func find(_ win: AXUIElement) -> Box? {
        var fields: [AXUIElement] = [], secure: AXUIElement?, buttons: [AXUIElement] = [], texts: [String] = []
        func walk(_ e: AXUIElement, _ depth: Int) {
            guard depth < 8 else { return }
            let r = role(e)
            if r == kAXTextFieldRole as String {
                if (attr(e, kAXSubroleAttribute) as String?) == kAXSecureTextFieldSubrole as String { secure = e } else { fields.append(e) }
            } else if r == kAXButtonRole as String { buttons.append(e) }
            else if r == kAXStaticTextRole as String, let v: String = attr(e, kAXValueAttribute) { texts.append(v) }
            for c in (attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { walk(c, depth + 1) }
        }
        walk(win, 0)
        guard let pw = secure, texts.contains(where: { $0.localizedCaseInsensitiveContains("Apple ID") }) else { return nil }
        let install = buttons.first { ((attr($0, kAXTitleAttribute) as String?) ?? "").localizedCaseInsensitiveContains("install") }
            ?? (attr(win, kAXDefaultButtonAttribute) as AXUIElement?)
        return Box(window: win, email: fields.first, password: pw, install: install)
    }

    func fill(_ box: Box) {
        busy = true
        guard hasSaved else {
            status = "no Apple ID saved yet"
            askToSave { [weak self] typed in
                self?.busy = false
                if let typed { self?.busy = true; self?.put(typed, into: box) }
            }
            return
        }
        // nothing is read from the keychain before Touch ID / the Mac password
        authenticate { [weak self] ctx in
            guard let self else { return }
            guard let ctx else { self.status = "Touch ID cancelled"; self.busy = false; return }
            DispatchQueue.global(qos: .userInitiated).async {
                let saved = self.load(context: ctx)
                DispatchQueue.main.async {
                    if let saved { self.put(saved, into: box); return }
                    // e.g. the Secure Enclave key stopped working: ask for the Apple ID again instead of failing quietly
                    mtlog("altsignin: unseal failed, asking again")
                    self.status = "couldn't open the saved Apple ID"
                    self.askToSave { typed in
                        self.busy = false
                        if let typed { self.busy = true; self.put(typed, into: box) }
                    }
                }
            }
        }
    }

    func put(_ saved: (email: String, password: String), into box: Box) {
        defer { busy = false }
        if let e = box.email {
            let cur: String = attr(e, kAXValueAttribute) ?? ""
            if cur.trimmingCharacters(in: .whitespaces).lowercased() != saved.email.lowercased() {
                AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, saved.email as CFString)
            }
        }
        AXUIElementSetAttributeValue(box.password, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let r = AXUIElementSetAttributeValue(box.password, kAXValueAttribute as CFString, saved.password as CFString)
        let n: Int = attr(box.password, kAXNumberOfCharactersAttribute) ?? -1
        guard r == .success, n != 0 else { status = "couldn't fill the box (\(r.rawValue))"; mtlog("altsignin: fill failed \(r.rawValue) n=\(n)"); return }
        if let b = box.install { AXUIElementPerformAction(b, kAXPressAction as CFString) }
        status = "signed in \(Date().formatted(date: .omitted, time: .shortened))"
        mtlog("altsignin: filled AltServer sign-in")
    }

    // MARK: saving (once)
    /// Hands back what was typed (already saved), or nil.
    func askToSave(_ done: @escaping ((email: String, password: String)?) -> Void) {
        let a = NSAlert()
        a.messageText = "Use Touch ID for AltServer?"
        a.informativeText = "Save your Apple ID once. From then on, Touch ID fills AltServer's sign-in box for you. It's kept in your keychain."
        let email = NSTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 24))
        email.placeholderString = "Apple ID"; email.contentType = .username
        email.stringValue = UserDefaults.standard.string(forKey: "altSignInEmail") ?? ""
        let pw = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        pw.placeholderString = "Password"; pw.contentType = .password
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 54)); v.addSubview(email); v.addSubview(pw)
        a.accessoryView = v
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Not Now")
        a.window.initialFirstResponder = email.stringValue.isEmpty ? email : pw
        NSApp.activate(ignoringOtherApps: true)
        let ok = a.runModal() == .alertFirstButtonReturn && !email.stringValue.isEmpty && !pw.stringValue.isEmpty
        let typed = (email: email.stringValue.trimmingCharacters(in: .whitespaces), password: pw.stringValue)
        if ok { save(email: typed.email, password: typed.password) }
        done(ok ? typed : nil)
    }

    func save(email: String, password: String) {
        // Seal to the Secure Enclave. A Mac without one (old Intel) keeps the plain item, still only read after Touch ID.
        let sealed = SecureEnclave.isAvailable ? try? seal(password) : nil
        if SecureEnclave.isAvailable && sealed == nil { status = "couldn't seal the password"; mtlog("altsignin: seal failed"); return }
        // update in place, so a failed write never leaves nothing saved
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AltSignIn.service]
        let fields: [String: Any] = [kSecAttrAccount as String: email, kSecValueData as String: sealed ?? Data(password.utf8),
                                     kSecAttrLabel as String: AltSignIn.service, kSecAttrGeneric as String: sealed != nil ? AltSignIn.sealedMarker : Data()]
        var r = SecItemUpdate(match as CFDictionary, fields as CFDictionary)
        if r == errSecItemNotFound { r = SecItemAdd(match.merging(fields) { $1 } as CFDictionary, nil) }
        UserDefaults.standard.set(email, forKey: "altSignInEmail")
        status = r == errSecSuccess ? "Apple ID saved" : "couldn't save (\(r))"
        mtlog("altsignin: save \(r) sealed=\(sealed != nil)")
    }

    /// The raw keychain item. For a sealed item `data` is the encrypted bundle, useless without Touch ID.
    func copyItem() -> (account: String, data: Data, generic: Data?)? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AltSignIn.service,
                                kSecReturnAttributes as String: true, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? [String: Any],
              let acct = d[kSecAttrAccount as String] as? String, let data = d[kSecValueData as String] as? Data else { return nil }
        return (acct, data, d[kSecAttrGeneric as String] as? Data)
    }

    /// Only called with a context that has just passed Touch ID / the Mac password; the Secure Enclave refuses without it.
    func load(context: LAContext) -> (email: String, password: String)? {
        guard let item = copyItem() else { return nil }
        guard item.generic == AltSignIn.sealedMarker else {
            return String(data: item.data, encoding: .utf8).map { (item.account, $0) }
        }
        do {
            let s = try PropertyListDecoder().decode(Sealed.self, from: item.data)
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: s.key, authenticationContext: context)
            let secret = try key.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(rawRepresentation: s.ephemeral))
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: s.box), using: symmetricKey(secret, s.ephemeral))
            return String(data: plain, encoding: .utf8).map { (item.account, $0) }
        } catch {
            mtlog("altsignin: unseal \(error)")
            return nil
        }
    }

    /// A new Secure Enclave key that works only after Touch ID / the Mac password (the same check as before), and the
    /// password encrypted to it. Uses only the key's public half, so it asks for nothing.
    func seal(_ password: String) throws -> Data {
        var err: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .userPresence], &err) else {
            throw err!.takeRetainedValue() as Error
        }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let oneOff = P256.KeyAgreement.PrivateKey()
        let secret = try oneOff.sharedSecretFromKeyAgreement(with: key.publicKey)
        let ephemeral = oneOff.publicKey.rawRepresentation
        guard let box = try AES.GCM.seal(Data(password.utf8), using: symmetricKey(secret, ephemeral)).combined else {
            throw CryptoKitError.incorrectParameterSize
        }
        return try PropertyListEncoder().encode(Sealed(key: key.dataRepresentation, ephemeral: ephemeral, box: box))
    }

    func symmetricKey(_ secret: SharedSecret, _ ephemeral: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral, sharedInfo: Data(AltSignIn.service.utf8), outputByteCount: 32)
    }

    var hasSaved: Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AltSignIn.service]
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    func forget() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AltSignIn.service] as CFDictionary)
    }

    // MARK: AX helpers
    func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v as? T
    }
    func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) ?? "" }
}
