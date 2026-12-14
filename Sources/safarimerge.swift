import AppKit

final class SafariMerge: NSObject {
    static let shared = SafariMerge()
    private var panel:NSPanel?
    private var timer:Timer?
    private var command:AXUIElement?
    private var owner:pid_t = 0
    private var lastProbe:TimeInterval = 0
    private func elements(_ e:AXUIElement)->[AXUIElement] {
        axAttr(e,kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    private func element(_ e:AXUIElement,_ key:String)->AXUIElement? {
        guard let raw=axAttr(e,key),CFGetTypeID(raw)==AXUIElementGetTypeID() else{return nil}
        return (raw as! AXUIElement)
    }
    private func frame(_ el:AXUIElement)->CGRect? {
        var f=CGRect.zero
        guard let raw=axAttr(el,"AXFrame"),CFGetTypeID(raw)==AXValueGetTypeID(),
              AXValueGetValue(raw as! AXValue,.cgRect,&f),!f.isEmpty else{return nil}
        return f
    }
    func commandFor(_ app:AXUIElement)->AXUIElement? {
        guard let bar=element(app,kAXMenuBarAttribute) else{return nil}
        for m in elements(bar).reversed() {
            for group in elements(m) {
                for item in elements(group) where axAttr(item,kAXIdentifierAttribute) as? String == "MergeAllWindows" {return item}
            }
        }
        return nil
    }
    func position(_ root:AXUIElement)->CGRect? {
        guard let w=element(root,kAXFocusedWindowAttribute),
              let bar=elements(w).first(where:{axAttr($0,kAXRoleAttribute) as? String == kAXToolbarRole}),
              let f=frame(bar), f.height>=34, let top=NSScreen.screens.first?.frame.maxY else {return nil}
        let slots=elements(bar).compactMap(frame).filter{$0.intersects(f)}.sorted{$0.minX<$1.minX}
        for (a,b) in zip(slots,slots.dropFirst()).reversed() where b.minX-a.maxX >= 54 {
            let r=CGRect(x:b.minX-45,y:top-f.midY-17,width:34,height:34)
            if NSScreen.screens.contains(where:{$0.frame.contains(r)}) {return r}
        }
        return nil
    }
    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main){[weak self] _ in self?.refresh()}
        timer=Timer.scheduledTimer(withTimeInterval:0.32,repeats:true){[weak self] _ in self?.refresh()}
        refresh()
    }
    private func refresh() {
        guard Feature.on("safariMerge"),let a=NSWorkspace.shared.frontmostApplication,a.bundleIdentifier=="com.apple.Safari",
              NSEvent.pressedMouseButtons == 0 else {
            if NSEvent.pressedMouseButtons == 0 || NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.Safari" {panel?.orderOut(nil)}
            return
        }
        let root=AXUIElementCreateApplication(a.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.07)
        let now=ProcessInfo.processInfo.systemUptime
        if owner != a.processIdentifier || now-lastProbe>6 {
            owner=a.processIdentifier
            lastProbe=now
            command=commandFor(root)
        }
        guard let cmd=command,axAttr(cmd,kAXEnabledAttribute) as? Bool == true,
              let r=position(root) else {panel?.orderOut(nil);return}
        if panel == nil {
            let p=NSPanel(contentRect:r,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
            p.backgroundColor = .clear
            p.isOpaque=false
            p.level = .floating
            p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
            p.hidesOnDeactivate=false
            p.isReleasedWhenClosed=false
            let b=NSButton(image:NSImage(systemSymbolName:"rectangle.on.rectangle",accessibilityDescription:"Merge All Windows")!,target:self,action:#selector(merge))
            b.bezelStyle = .glass
            b.toolTip="Merge All Windows"
            b.setAccessibilityLabel("Merge All Windows")
            b.imagePosition = .imageOnly
            b.frame=CGRect(origin:.zero,size:r.size)
            p.contentView=b
            panel=p
        }
        if panel?.frame != r {panel?.setFrame(r,display:true)}
        if panel?.isVisible != true {panel?.orderFrontRegardless()}
    }
    @objc private func merge() {
        guard let a=NSWorkspace.shared.frontmostApplication,a.bundleIdentifier=="com.apple.Safari",a.processIdentifier==owner,
              let item=commandFor(AXUIElementCreateApplication(owner)),axAttr(item,kAXEnabledAttribute) as? Bool == true else {return}
        if AXUIElementPerformAction(item,kAXPressAction as CFString) == .success {panel?.orderOut(nil);lastProbe=0}
    }
}
