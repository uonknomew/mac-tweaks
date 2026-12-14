// Mouse side buttons remapped to ⌘[ (back) and ⌘] (forward). Both within 70 ms = Glass Ring (or Logi's Actions Ring, ⌃⌥⌘9).
// Rear (mouse4): tap = Back (sent on release). Hold + move up/down = pinch zoom, left/right = rotate,
// sent as the same gesture events a trackpad makes. Front (mouse5): gestures, see gesturebutton.swift.
import AppKit
import CoreGraphics
import Foundation

final class SideChord {
    private var tap: CFMachPort?
    private var pending: CGEvent?
    private var chorded: Set<Int64> = []
    private static let marker: Int64 = 0x0D155EA
    private static let keys: Set<Int64> = [33, 30]
    var post: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }
    var ring: () -> Void = {
        // Our glass ring (glassring.swift) unless it is switched off in the menu; then Logi's own opens.
        if GlassRing.shared.enabled {
            GlassRing.shared.toggle()
            mtlog("side chord -> Glass Ring")
            return
        }
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: 25, keyDown: down) else { continue }
            e.flags = [.maskControl, .maskAlternate, .maskCommand]; e.post(tap: .cghidEventTap)
        }
        mtlog("side chord -> Actions Ring")
    }

    var gestures = GestureAgent.shared
    func start() {
        gestures.onMove = { [weak self] x, y in self?.moved(x, y) }
        gestures.start()
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, e, ctx in
            let me = Unmanaged<SideChord>.fromOpaque(ctx!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }; return Unmanaged.passUnretained(e) }
            return me.swallow(type, e) ? nil : Unmanaged.passUnretained(e)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { mtlog("side chord: tapCreate failed"); return }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        mtlog("side chord: ready")
    }

    func swallow(_ type: CGEventType, _ e: CGEvent) -> Bool {
        guard Feature.on("sideButtons") || pending != nil || !chorded.isEmpty || gestures.rec.held else { return false }
        let code = e.getIntegerValueField(.keyboardEventKeycode)
        guard Self.keys.contains(code), e.getIntegerValueField(.eventSourceUserData) != Self.marker else { return false }
        let pendingCode = pending?.getIntegerValueField(.keyboardEventKeycode)
        let cmdOnly = e.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate]) == .maskCommand
        // front button (⌘]) = gesture button: hold + move = action, tap = its click action
        if code == 30 {
            if chorded.contains(code) { if type == .keyUp { chorded.remove(code) }; return true }
            if type == .keyDown && !gestures.rec.held {
                guard cmdOnly else { return false }
                if pendingCode == 33 && axis == nil && CFAbsoluteTimeGetCurrent() - downAt < 0.15 { pending = nil; chorded = Self.keys; DispatchQueue.main.async { self.ring() }; return true }
            }
            if type == .keyUp && !gestures.rec.held { return false }
            return gestures.handle(type, e) == nil
        }
        if type == .keyDown && gestures.rec.held && gestures.rec.travel < gestures.rec.threshold && CFAbsoluteTimeGetCurrent() - gestures.rec.downAt < 0.15 {
            gestures.cancel(); chorded = Self.keys; DispatchQueue.main.async { self.ring() }; return true
        }
        if type == .keyUp {
            if chorded.remove(code) != nil { return true }
            guard let down = pending else { return false }
            pending = nil
            mtlog("mouse4 up: \(axis.map { "\($0)" } ?? "tap") held \(Int((CFAbsoluteTimeGetCurrent() - downAt) * 1000)) ms, \(moves) move events, sent \(String(format: "%.2f", sent))")
            if axis == nil { replay(down); replay(e) } else { endZoom() }   // plain tap = Back
            return true
        }
        if chorded.contains(code) { return true }
        if pending != nil { return true }   // auto-repeat while held
        guard cmdOnly, e.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return false }
        pending = e.copy(); downAt = CFAbsoluteTimeGetCurrent(); axis = nil; travelX = 0; travelY = 0; moves = 0; sent = 0
        watch()
        return true
    }

    // MARK: zoom / rotate while mouse4 is held
    private enum Axis { case zoom, rotate }
    private var axis: Axis?
    private var downAt = 0.0, travelX = 0.0, travelY = 0.0
    private var watchdog: Timer?
    private var moves = 0, sent = 0.0   // for the log line
    private var began = false, carry = 0.0, lastSent = 0.0
    var freeze: (Bool) -> Void = { CGAssociateMouseAndMouseCursorPosition($0 ? 0 : 1) }
    /// trackpad gesture event: HID subtype 8 = magnify, 5 = rotate; phase 1 began, 2 changed, 4 ended
    var gesture: (Int64, Double, Int64) -> Void = { subtype, value, phase in SideChord.gestureEvent(subtype, value, phase)?.post(tap: .cghidEventTap) }
    static func gestureEvent(_ subtype: Int64, _ value: Double, _ phase: Int64) -> CGEvent? {
        guard let e = CGEvent(source: nil) else { return nil }
        e.flags = []   // the held side button also holds ⌘; a trackpad pinch carries no modifier
        e.setIntegerValueField(CGEventField(rawValue: 55)!, value: 29)        // NSEventTypeGesture
        e.setIntegerValueField(CGEventField(rawValue: 110)!, value: subtype)
        e.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)
        e.setDoubleValueField(CGEventField(rawValue: 113)!, value: value)
        return e
    }
    func moved(_ dx: Double, _ dy: Double) {
        guard pending != nil else { return }
        var x = dx, y = dy
        moves += 1
        if axis == nil {
            travelX += dx; travelY += dy
            guard (travelX * travelX + travelY * travelY).squareRoot() >= 10 else { return }
            axis = abs(travelY) >= abs(travelX) ? .zoom : .rotate
            x = travelX; y = travelY
            freeze(true)
            began = false; carry = 0; lastSent = 0
        }
        carry += axis == .zoom ? -y * 0.002 : -x * 0.15          // up = zoom in; right = clockwise (degrees)
        if CFAbsoluteTimeGetCurrent() - lastSent >= 1.0 / 120 { flushGesture() }   // 8000 Hz mouse: batch, don't flood apps
    }
    /// The first event carries a real amount, as a trackpad's does: Safari picks pinch direction (tab overview) from it.
    private func flushGesture() {
        guard let a = axis, carry != 0 else { return }
        sent += carry
        gesture(a == .zoom ? 8 : 5, carry, began ? 2 : 1)
        began = true; carry = 0; lastSent = CFAbsoluteTimeGetCurrent()
    }
    private func endZoom() {
        if let a = axis { flushGesture(); gesture(a == .zoom ? 8 : 5, 0, 4); freeze(false) }
        axis = nil; watchdog?.invalidate()
    }
    /// a lost key-up must never leave the pointer frozen
    private func watch() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] t in
            guard let self, self.pending != nil else { t.invalidate(); return }
            let since = CFAbsoluteTimeGetCurrent() - self.downAt
            if since > 15 || (since > 0.5 && self.axis != nil && !CGEventSource.keyState(.hidSystemState, key: 33)) { self.pending = nil; self.endZoom() }
        }
    }

    private func replay(_ e: CGEvent) {
        guard let c = e.copy() else { return }
        c.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        post(c)
    }
}
