import AppKit
import os

/// All of the app's event taps run on one thread of their own, never on the main one. A tap that filters holds back
/// every key and click on the Mac until it answers, so with a busy main thread (a game taking every core, an 8000 Hz
/// mouse) the whole Mac felt seconds late. Here the common case is settled on the spot; only an event a tweak is
/// really interested in is put to the main thread, and even then for a fixed time at most, after which it passes.

/// A value the input thread and the main thread share. The unfair lock lends its holder the waiter's priority.
final class Shared<T>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<T>
    init(_ value: T) { lock = OSAllocatedUnfairLock(uncheckedState: value) }
    var value: T {
        get { lock.withLockUnchecked { $0 } }
        set { lock.withLockUnchecked { $0 = newValue } }
    }
    func with<R>(_ body: (inout T) -> R) -> R { lock.withLockUnchecked(body) }
}

final class InputHub {
    static let shared = InputHub()
    /// Runs on the input thread. nil = swallow the event.
    typealias Handler = (CGEventType, CGEvent) -> CGEvent?
    enum Level: Hashable { case device, session }      // device: before the cursor moves; session: on the way to the apps

    private var loop: CFRunLoop!
    private var chains: [Level: [(order: Int, mask: CGEventMask, handle: Handler)]] = [:]
    private var gaps: [() -> Void] = []
    private var taps: [InputTap] = []                  // only on `queue`
    private var health: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "input.health", qos: .userInitiated)

    private init() {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [unowned self] in
            loop = CFRunLoopGetCurrent()
            var context = CFRunLoopSourceContext()
            CFRunLoopAddSource(loop, CFRunLoopSourceCreate(nil, 0, &context), .commonModes)   // keeps the loop alive
            Self.runAhead()
            ready.signal()
            while true { CFRunLoopRunInMode(.defaultMode, 1e9, false) }
        }
        thread.name = "input"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    /// Time-constraint scheduling, as audio threads use: a few microseconds of work per event, run at once even when
    /// every core is taken.
    private static func runAhead() {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        func ticks(_ ms: Double) -> UInt32 { UInt32(ms * 1e6 * Double(base.denom) / Double(base.numer)) }
        var policy = thread_time_constraint_policy_data_t(period: 0, computation: ticks(0.5), constraint: ticks(3), preemptible: 1)
        let count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
            }
        }
        if result != KERN_SUCCESS { mtlog("input: time-constraint scheduling refused (\(result))") }
    }

    /// Adds a tweak's handler (before `open`). The lowest `order` sees an event first.
    func watch(_ level: Level, order: Int, _ types: [CGEventType], _ handle: @escaping Handler) {
        if health != nil { mtlog("input: a handler was added too late and never runs (\(level) \(order))") }
        chains[level, default: []].append((order, InputTap.mask(types), handle))
    }

    /// `reset` runs on the main thread after macOS had switched the taps off, so key-ups may have been missed.
    func afterGap(_ reset: @escaping () -> Void) { gaps.append(reset) }

    /// Creates the two shared taps, once every tweak has added its handlers.
    func open() {
        for level in [Level.device, .session] {
            let chain = (chains[level] ?? []).sorted { $0.order < $1.order }
            guard !chain.isEmpty else { continue }
            let tap = InputTap(level == .device ? "device" : "session", at: level == .device ? .cghidEventTap : .cgSessionEventTap,
                               mask: chain.reduce(0) { $0 | $1.mask }) { _, event in
                var event = event
                for entry in chain {
                    let type = event.type                          // a handler may have turned the event into another kind
                    guard entry.mask & (1 << CGEventMask(type.rawValue)) != 0 else { continue }
                    guard let next = entry.handle(type, event) else { return nil }
                    event = next
                }
                return event
            }
            tap.recovered = { [gaps] in gaps.forEach { $0() } }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
        health = timer
        mtlog("input: \(queue.sync { taps.count }) hooks on their own thread, \(ready ? "ready" : "waiting for Accessibility")")
    }

    fileprivate func add(_ tap: InputTap) { queue.sync { taps.append(tap); tap.make() } }
    fileprivate func attach(_ source: CFRunLoopSource) { CFRunLoopAddSource(loop, source, .commonModes); CFRunLoopWakeUp(loop) }
    fileprivate func detach(_ source: CFRunLoopSource) { CFRunLoopRemoveSource(loop, source, .commonModes) }

    var ready: Bool { queue.sync { taps }.allSatisfy(\.healthy) }

    private var checks = 0
    private func check() {
        for tap in taps where !tap.healthy { tap.repair() }
        checks += 1
        guard checks >= 300 else { return }                        // every ten minutes, if there was any input
        checks = 0
        if let line = Stats.shared.report() { mtlog(line) }
    }

    // MARK: between the threads

    /// Runs `work` on the input thread, between two events.
    func perform(_ work: @escaping () -> Void) {
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(loop)
    }
    func perform(after seconds: Double, _ work: @escaping () -> Void) {
        queue.asyncAfter(deadline: .now() + seconds) { [self] in perform(work) }
    }

    /// Runs `work` on the main thread's next turn, in order, also while it tracks a menu or shows a dialog. Never waits.
    static func onMain(_ work: @escaping () -> Void) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private final class Question {
        private enum State { case waiting, running, settled(Bool), expired }
        private let state = Shared(State.waiting)
        let done = DispatchSemaphore(value: 0)

        func begin() -> Bool { state.with { if case .waiting = $0 { $0 = .running; return true } else { return false } } }
        /// false = the event has gone on without an answer
        func settle(_ answer: Bool) -> Bool {
            let inTime = state.with { s in if case .running = s { s = .settled(answer); return true } else { return false } }
            if inTime { done.signal() }
            return inTime
        }
        var running: Bool { state.with { if case .running = $0 { return true } else { return false } } }
        /// Ends the wait: the answer, or nil if there is none (and none will count any more).
        func close() -> Bool? { state.with { if case .settled(let answer) = $0 { return answer } else { $0 = .expired; return nil } } }
    }
    private let behind = Shared(false)            // the main thread missed a question and hasn't come back since

    /// Lets the main thread decide about one event. It returns what to do with it (the event is swallowed) or nil (the
    /// event goes on its way). If the main thread hasn't begun after `wait` seconds, or finished after `finish` more,
    /// the event passes and nothing is done. While it stays stuck the next events don't wait at all, so a stall costs
    /// one short wait, not one per key.
    func ask(_ wait: Double, finish: Double = 0.25, _ decide: @escaping () -> (() -> Void)?) -> Bool {
        if Thread.isMainThread { let action = decide(); action?(); return action != nil }
        if behind.value { return false }
        let question = Question()
        Self.onMain {
            guard question.begin() else { return }
            let action = decide()
            if question.settle(action != nil) { action?() }
        }
        if question.done.wait(timeout: .now() + wait) == .timedOut, question.running { _ = question.done.wait(timeout: .now() + finish) }
        if let answer = question.close() { return answer }
        behind.value = true
        Stats.shared.miss()
        Self.onMain { [behind] in behind.value = false }
        return false
    }
}

/// One event tap on the input thread.
final class InputTap {
    let name: String
    private let location: CGEventTapLocation, place: CGEventTapPlacement, mask: CGEventMask
    private let handle: InputHub.Handler
    private struct Hook { var port: CFMachPort?, source: CFRunLoopSource?, wanted: Bool }
    private let hook: Shared<Hook>
    /// Called on the main thread after macOS had switched the tap off.
    var recovered: (() -> Void)?

    static func mask(_ types: [CGEventType]) -> CGEventMask { types.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) } }

    init(_ name: String, at location: CGEventTapLocation, place: CGEventTapPlacement = .headInsertEventTap, armed: Bool = true,
         mask: CGEventMask, _ handle: @escaping InputHub.Handler) {
        self.name = name; self.location = location; self.place = place; self.mask = mask; self.handle = handle
        hook = Shared(Hook(port: nil, source: nil, wanted: armed))
        InputHub.shared.add(self)                                  // which also keeps it alive
    }

    /// Switches the tap on or off (any thread). While off it costs nothing.
    var armed: Bool {
        get { hook.value.wanted }
        set {
            hook.with {
                guard $0.wanted != newValue else { return }
                $0.wanted = newValue
                if let port = $0.port { CGEvent.tapEnable(tap: port, enable: newValue) }
            }
        }
    }

    var healthy: Bool {
        let now = hook.value
        guard let port = now.port, CFMachPortIsValid(port) else { return false }
        return CGEvent.tapIsEnabled(tap: port) == now.wanted
    }

    /// On the health queue, like `repair`.
    fileprivate func make() {
        guard AXIsProcessTrusted() else { return }
        let callback: CGEventTapCallBack = { _, type, event, context in
            Unmanaged<InputTap>.fromOpaque(context!).takeUnretainedValue().receive(type, event)
        }
        guard let port = CGEvent.tapCreate(tap: location, place: place, options: .defaultTap, eventsOfInterest: mask,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { mtlog("input: \(name) hook unavailable"); return }
        InputHub.shared.attach(source)
        hook.with {
            $0.port = port; $0.source = source
            CGEvent.tapEnable(tap: port, enable: $0.wanted)
        }
    }

    fileprivate func repair() {
        let old = hook.value
        if let port = old.port, CFMachPortIsValid(port) {
            let wanted = hook.with { CGEvent.tapEnable(tap: port, enable: $0.wanted); return $0.wanted }
            if CGEvent.tapIsEnabled(tap: port) == wanted {
                if wanted { mtlog("input: \(name) hook was off, on again"); restored() }
                return
            }
        }
        hook.with { $0.port = nil; $0.source = nil }
        if let source = old.source { InputHub.shared.detach(source) }
        if let port = old.port { CFMachPortInvalidate(port) }
        make()
        if old.port != nil { mtlog("input: \(name) hook made again"); restored() }
    }

    private func restored() { if let recovered { InputHub.onMain(recovered) } }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let wanted = hook.with { h in
                if h.wanted, let port = h.port { CGEvent.tapEnable(tap: port, enable: true) }
                return h.wanted
            }
            if wanted {
                mtlog("input: \(name) hook was switched off (\(type == .tapDisabledByTimeout ? "too slow" : "by macOS")), on again")
                restored()
            }
            return Unmanaged.passUnretained(event)
        }
        let made = event.timestamp, began = DispatchTime.now().uptimeNanoseconds
        let result = handle(type, event)
        Stats.shared.add(made, began, DispatchTime.now().uptimeNanoseconds)
        return result.map { Unmanaged.passUnretained($0) }
    }
}

/// What the hooks cost, in the log every ten minutes: how long events were held here, and how old they already were.
private final class Stats {
    static let shared = Stats()
    private struct Counts { var events = 0, held: UInt64 = 0, slow = 0, missed = 0, worst: UInt64 = 0, late = 0, oldest: UInt64 = 0 }
    private let counts = Shared(Counts())

    func add(_ made: UInt64, _ began: UInt64, _ ended: UInt64) {
        let took = ended - began, age = made > 0 && began > made ? began - made : 0
        counts.with {
            $0.events += 1; $0.held += took
            if took > 8_000_000 { $0.slow += 1 }
            $0.worst = max($0.worst, took)
            guard age > 50_000_000, age < 60_000_000_000 else { return }      // events made by programs can carry any time
            $0.late += 1; $0.oldest = max($0.oldest, age)
        }
    }
    func miss() { counts.with { $0.missed += 1 } }

    func report() -> String? {
        let c = counts.with { c in defer { c = Counts() }; return c }
        guard c.events > 0 else { return nil }
        return "input: \(c.events) events held \(c.held / UInt64(c.events) / 1000) µs on average, \(c.worst / 1_000_000) ms at worst, "
            + "\(c.slow) over 8 ms; \(c.late) were over 50 ms old on arrival (oldest \(c.oldest / 1_000_000) ms); main thread missed \(c.missed)"
    }
}

/// The app in front, readable from any thread without asking the system each time.
enum FrontApp {
    private struct Now { var pid: pid_t = 0, bundle = "", fullScreenGame = false }
    private static let now = Shared(Now())
    private static let queue = DispatchQueue(label: "input.game", qos: .utility)
    private static var timer: DispatchSourceTimer?
    private static let launchers: Set<String> = ["org.prismlauncher.PrismLauncher", "com.valvesoftware.steam", "com.apple.games", "com.apple.Chess"]
    private static let cursorVisible = dlsym(dlopen(nil, RTLD_LAZY), "CGCursorIsVisible").map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }

    static var pid: pid_t { now.value.pid }
    static var bundle: String { now.value.bundle }
    /// A game fills a screen and has taken the pointer: clicks and keys are the game's.
    static var playing: Bool { now.value.fullScreenGame && cursorVisible?() == 0 }
    static var fullScreenGame: Bool { now.value.fullScreenGame }

    static func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in look() }
        }
        look()
    }

    private static func look() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier, id = app.bundleIdentifier ?? ""
        let bundle = app.bundleURL, path = app.executableURL?.path ?? "", name = app.localizedName
        now.with { if $0.pid != pid { $0 = Now(pid: pid, bundle: id) } }
        queue.async {
            timer?.cancel(); timer = nil
            guard isGame(id, bundle, path, name) else { return }
            func update() { let full = fills(pid); now.with { if $0.pid == pid { $0.fullScreenGame = full } } }
            update()
            // it may go between a window and full screen without telling anyone
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 3, leeway: .seconds(1))
            t.setEventHandler { update() }
            t.resume()
            timer = t
        }
    }

    private static func isGame(_ id: String, _ bundle: URL?, _ path: String, _ name: String?) -> Bool {
        if launchers.contains(id) { return false }
        if path.contains("/steamapps/") || path.contains("wine64") || name == "java" { return true }
        let category = bundle.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String }
        return category?.hasSuffix("games") == true
    }

    private static func fills(_ pid: pid_t) -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let screens = ids.prefix(Int(count)).map(CGDisplayBounds)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { w in
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b) else { return false }
            // a notched display keeps its menu-bar strip out of a full-screen window
            return screens.contains { $0.width - r.width < 2 && $0.height - r.height < 45 && $0.insetBy(dx: -2, dy: -2).contains(r) }
        }
    }
}
