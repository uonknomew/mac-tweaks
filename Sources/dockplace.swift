import CoreGraphics
import Foundation
import XPC

/// Opens the real Dock on a chosen display.
///
/// macOS places a side Dock by starting at the main display and stepping left or right, so a display above or below the main
/// one never gets a Dock on its own left or right edge. The Dock also takes a display by number, on the channel an iPad used
/// as a second display goes through: message 1 asks where it is, message 2 moves it there and opens it, message 100 is its
/// answer. Because a move opens the Dock, it is only asked for at the moment the pointer pushes on the edge.
/// Changing the Dock's side makes macOS place it afresh, which is also what takes it back to the main display.
final class DockPlacement {
    private enum Message { static let whereIsIt: UInt64 = 1, moveTo: UInt64 = 2, isOn: UInt64 = 100 }
    /// More than one look: a side set moments before the push may still be on its way through the Dock.
    private static let checks: [TimeInterval] = [0, 0.15, 0.4]
    private static let moveLimit = 3

    private let connect: () -> xpc_connection_t
    private let log: (String) -> Void
    private var connection: xpc_connection_t?
    private var target: CGDirectDisplayID?
    private var allowed: () -> Bool = { false }
    private var plan = 0
    private var moves = 0
    private var movedAt: Date?
    /// Told about every move, since the Dock is open from then on.
    var moved: () -> Void = {}
    /// Set when the Dock went away right after a move. Then the feature stays off until Mac Tweaks starts again.
    private(set) var broken = false
    /// Where the Dock said it was, last time it was asked.
    private(set) var display: CGDirectDisplayID?

    init(connect: @escaping () -> xpc_connection_t = { xpc_connection_create_mach_service("com.apple.dock.sidecar", .main, 0) },
         log: @escaping (String) -> Void) {
        self.connect = connect
        self.log = log
    }

    /// Open the Dock on `display` if it lives on another one. If it is already there, macOS opens it by itself.
    /// `allowed` is asked before each move.
    func open(on display: CGDirectDisplayID, while allowed: @escaping () -> Bool) {
        guard !broken else { return }
        plan += 1
        moves = 0
        target = display
        self.allowed = allowed
        let current = plan
        for delay in Self.checks {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.plan == current else { return }
                self.send(Message.whereIsIt)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.checks.last! + 0.6) { [weak self] in
            guard let self, self.plan == current else { return }
            if self.display != display, self.moves > 0 { self.log("dock edges: the Dock stayed on display \(self.display ?? 0), wanted \(display)") }
            self.stop()
        }
    }

    /// Forget the request and let go of the channel, so an iPad can use it.
    func stop() {
        plan += 1
        target = nil
        allowed = { false }
        if let connection { self.connection = nil; xpc_connection_cancel(connection) }
    }

    private func send(_ message: UInt64, display: CGDirectDisplayID? = nil) {
        guard !broken else { return }
        let line: xpc_connection_t
        if let connection { line = connection } else {
            line = connect()
            connection = line
            xpc_connection_set_event_handler(line) { [weak self] event in
                guard let self, let open = self.connection, xpc_equal(open, line) else { return }
                self.received(event)
            }
            xpc_connection_resume(line)
        }
        let request = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(request, "msg", message)
        if let display { xpc_dictionary_set_uint64(request, "disp", UInt64(display)) }
        xpc_connection_send_message(line, request)
    }

    private func received(_ event: xpc_object_t) {
        guard xpc_get_type(event) == XPC_TYPE_DICTIONARY else {
            // The Dock closed the line: it restarted, or this version of macOS does not offer the channel.
            if let movedAt, Date().timeIntervalSince(movedAt) < 3 {
                broken = true
                log("dock edges: the Dock restarted after being moved, not moving it again")
            }
            stop()
            return
        }
        guard xpc_dictionary_get_uint64(event, "msg") == Message.isOn else { return }
        let place = CGDirectDisplayID(truncatingIfNeeded: xpc_dictionary_get_uint64(event, "disp"))
        display = place
        guard let target, place != target, moves < Self.moveLimit, allowed() else { return }
        moves += 1
        movedAt = Date()
        send(Message.moveTo, display: target)
        moved()
    }
}
