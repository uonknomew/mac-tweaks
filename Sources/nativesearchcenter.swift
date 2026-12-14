import AppKit

// The native compact Search or Ask panel persists its center in AppKit coordinates.
final class NativeSearchCenter {
    static let shared = NativeSearchCenter()
    let domain = "com.apple.campo" as CFString
    let key = "lastWindowPosition" as CFString
    private var generation=0
    private var dragMonitor:Any?
    func start() {
        dragMonitor=NSEvent.addGlobalMonitorForEvents(matching:.leftMouseUp) { [weak self] _ in
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier=="com.apple.campo" else {return}
            self?.opened()
        }
        restoreCenter()
        NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main) { [weak self] _ in self?.restoreCenter() }
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in self?.restoreCenter() }
    }
    func opened() {
        guard Feature.on("searchCenter") else { return }
        generation += 1
        let token=generation
        for delay in [0.0,0.12,0.35,0.8] {
            DispatchQueue.main.asyncAfter(deadline:.now()+delay) { [weak self] in
                guard let self, self.generation==token else { return }
                self.restoreCenter()
                if delay>0 { self.alignPanel() }
            }
        }
    }
    private func alignPanel() {
        guard let app=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.campo").first,
              let top=NSScreen.screens.first?.frame.maxY else { return }
        let root=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.08)
        for w in axAttr(root,kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            guard let raw=axAttr(w,kAXSizeAttribute),CFGetTypeID(raw)==AXValueGetTypeID(),
                  let pos=axAttr(w,kAXPositionAttribute),CFGetTypeID(pos)==AXValueGetTypeID() else {continue}
            var size=CGSize.zero, origin=CGPoint.zero
            guard AXValueGetValue(raw as! AXValue,.cgSize,&size), AXValueGetValue(pos as! AXValue,.cgPoint,&origin),
                  abs(size.width-520)<2 || abs(size.width-410)<2, abs(size.height-311)<3,
                  (axAttr(w,kAXSubroleAttribute) as? String) != "AXStandardWindow" else {continue}
            let center=CGPoint(x:origin.x+size.width/2,y:top-origin.y-size.height/2)
            guard let screen=NSScreen.screens.first(where:{$0.frame.contains(center)}) else {continue}
            let rect=Self.centered(size,in:screen.frame)
            var wanted=CGPoint(x:rect.minX,y:top-rect.maxY)
            if hypot(wanted.x-origin.x,wanted.y-origin.y)>0.75,let v=AXValueCreate(.cgPoint,&wanted) {
                AXUIElementSetAttributeValue(w,kAXPositionAttribute as CFString,v)
            }
        }
    }
    func restoreCenter() {
        guard Feature.on("searchCenter"), let raw=CFPreferencesCopyAppValue(key,domain) as? String else { return }
        let saved=NSRectFromString(raw)
        guard saved.width>0,saved.height>0,let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main else { return }
        let target=Self.centered(saved.size,in:screen.frame)
        guard abs(saved.midX-target.midX)>0.5 || abs(saved.midY-target.midY)>0.5 else { return }
        CFPreferencesSetAppValue(key,NSStringFromRect(target) as CFString,domain)
        CFPreferencesAppSynchronize(domain)
    }
    static func centered(_ size:CGSize,in frame:CGRect)->CGRect {
        CGRect(x:frame.midX-size.width/2,y:frame.midY-size.height/2,width:size.width,height:size.height)
    }
}
