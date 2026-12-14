import AppKit

// Cut is a Finder copy until a verified chat attachment appears.
final class ChatFileMove {
    static let shared=ChatFileMove()
    private let board=NSPasteboard.general
    private let worker=DispatchQueue(label:"MacTweaks.ChatFiles",qos:.userInitiated)
    private var cutVersion:Int?
    private var request=UUID()
    private var waiting=false
    private struct Staged {
        let original:URL
        let copy:URL
        let identity:NSNumber
        let modified:Date
    }
    private func focused(_ pid:pid_t)->AXUIElement? {
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.08)
        return element(app,kAXFocusedUIElementAttribute)
    }
    private func element(_ e:AXUIElement,_ k:String)->AXUIElement? {
        guard let v=axAttr(e,k),CFGetTypeID(v)==AXUIElementGetTypeID() else{return nil}
        return (v as! AXUIElement)
    }
    func handle(_ e:CGEvent)->Bool {
        let code=e.getIntegerValueField(.keyboardEventKeycode)
        guard code==7 || code==9 || code==8,Feature.on("chatFileMove"),
              e.flags.intersection([.maskCommand,.maskAlternate,.maskControl,.maskShift]) == .maskCommand,
              e.getIntegerValueField(.keyboardEventAutorepeat)==0,let app=NSWorkspace.shared.frontmostApplication else{return false}
        if code != 9 {
            cutVersion=nil
            request=UUID()
            guard code==7,app.bundleIdentifier=="com.apple.finder",let f=focused(app.processIdentifier),
                  let role=axAttr(f,kAXRoleAttribute) as? String,!["AXTextField","AXTextArea","AXComboBox"].contains(role) else{return false}
            let version=board.changeCount,token=request
            e.setIntegerValueField(.keyboardEventKeycode,value:8)
            watchCopy(version,token,20)
            return false
        }
        guard !waiting,app.bundleIdentifier=="com.openai.codex",cutVersion==board.changeCount,
              let f=focused(app.processIdentifier),axAttr(f,kAXRoleAttribute) as? String=="AXTextArea",
              let parent=element(f,kAXParentAttribute),let area=element(parent,kAXParentAttribute),
              let urls=board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],!urls.isEmpty,
              Set(urls.map{$0.lastPathComponent}).count==urls.count else{return false}
        let token=request,version=board.changeCount
        waiting=true
        cutVersion=nil
        worker.async { [self] in
            let files=stage(urls)
            DispatchQueue.main.async { [self] in
                waiting=false
                guard request==token,board.changeCount==version,app.isActive,focused(app.processIdentifier)==f else{return}
                guard files.count==urls.count else {paste(app.processIdentifier);return}
                let before=labels(area)
                board.clearContents()
                guard board.writeObjects(files.map{$0.copy as NSURL}) else{return}
                paste(app.processIdentifier)
                confirm(files,area,before,token,24)
            }
        }
        return true
    }
    private func watchCopy(_ old:Int,_ token:UUID,_ tries:Int) {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.035) { [self] in
            guard request==token else{return}
            if board.changeCount==old {if tries>0{watchCopy(old,token,tries-1)};return}
            if board.types?.contains(.fileURL)==true {cutVersion=board.changeCount}
        }
    }
    private func paste(_ pid:pid_t) {
        for down in [true,false] {
            let key=CGEvent(keyboardEventSource:nil,virtualKey:9,keyDown:down)
            key?.flags = .maskCommand
            key?.postToPid(pid)
        }
    }
    private func stage(_ urls:[URL])->[Staged] {
        let fm=FileManager.default
        let dir=fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Mac Tweaks/Chat Attachments").appendingPathComponent(UUID().uuidString)
        do {
            try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            var files:[Staged]=[]
            for u in urls {
                let info=try fm.attributesOfItem(atPath:u.path)
                guard info[.type] as? FileAttributeType == .typeRegular, let id=info[.systemFileNumber] as? NSNumber,let date=info[.modificationDate] as? Date else {throw CocoaError(.fileReadUnsupportedScheme)}
                let target=dir.appendingPathComponent(u.lastPathComponent)
                try fm.copyItem(at:u,to:target)
                files.append(Staged(original:u,copy:target,identity:id,modified:date))
            }
            return files
        } catch {try? fm.removeItem(at:dir);return []}
    }
    private func labels(_ root:AXUIElement)->Set<String> {
        var queue=[root],result=Set<String>(),budget=120
        while let node=queue.popLast(),budget>0 {
            budget-=1
            let role=axAttr(node,kAXRoleAttribute) as? String
            if role=="AXTextArea" || role=="AXTextField" {continue}
            if role=="AXButton" || role=="AXImage" || role=="AXStaticText" || role=="AXLink" {
                for key in ["AXTitle","AXDescription","AXHelp","AXValue"] {
                    if let s=axAttr(node,key) as? String,!s.isEmpty {result.insert(s)}
                }
            }
            queue.append(contentsOf:axAttr(node,kAXChildrenAttribute) as? [AXUIElement] ?? [])
        }
        return result
    }
    private func confirm(_ files:[Staged],_ area:AXUIElement,_ before:Set<String>,_ token:UUID,_ tries:Int) {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { [self] in
            guard token==request,Feature.on("chatFileMove") else{return}
            let additions=labels(area).subtracting(before)
            let accepted=files.allSatisfy{file in
                let name=file.copy.lastPathComponent
                return additions.contains(where:{$0==name || $0=="Remove "+name || $0=="Remove attachment "+name || $0=="Remove file "+name})
            }
            if !accepted {
                if tries>0 {confirm(files,area,before,token,tries-1)}
                else {mtlog("chat move: no attachment confirmation, originals preserved")}
                return
            }
            worker.async { [self] in finish(files) }
        }
    }
    private func finish(_ files:[Staged]) {
        let fm=FileManager.default
        for file in files {
            let u=file.original
            guard fm.contentsEqual(atPath:u.path,andPath:file.copy.path),
                  let info=try? fm.attributesOfItem(atPath:u.path),info[.systemFileNumber] as? NSNumber == file.identity,
                  info[.modificationDate] as? Date == file.modified,info[.type] as? FileAttributeType == .typeRegular else{continue}
            do { try fm.trashItem(at:u,resultingItemURL:nil);mtlog("chat move: confirmed file moved to Trash") }
            catch {mtlog("chat move: original retained")}
        }
    }
}
