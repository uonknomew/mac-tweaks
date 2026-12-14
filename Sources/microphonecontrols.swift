import AppKit
import Carbon
import CoreAudio
import ApplicationServices
import IOKit.hid

let system = AudioObjectID(kAudioObjectSystemObject)
func addr(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { AudioObjectPropertyAddress(mSelector:s,mScope:scope,mElement:kAudioObjectPropertyElementMain) }
func uint(_ id: AudioObjectID,_ selector: AudioObjectPropertySelector,_ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32 {
 var a = addr(selector,scope); var v:UInt32=0; var n:UInt32=4
 _ = AudioObjectGetPropertyData(id,&a,0,nil,&n,&v); return v
}
// Audio devices you never want offered in Mac Tweaks' own pickers (monitor speakers etc.).
func isHiddenAudioDevice(_ name: String) -> Bool {
 let hidden = UserDefaults.standard.stringArray(forKey: "HiddenAudioDevices") ?? []
 return hidden.contains { name.localizedCaseInsensitiveContains($0) }
}
struct Mic { let id: AudioDeviceID; let name: String }
// Fallback-font aware width: plain size(withAttributes:) under-measures emoji and symbols like 🩻 and 𝄞.
func textWidth(_ text:String,_ font:NSFont)->CGFloat {
 { let f=NSTextField(labelWithString:text);f.font=font;return ceil(f.fittingSize.width) }()
}
func displayName(_ name:String) -> String {
 let cleaned=name.replacingOccurrences(of:"(?i)\\bmicrophone\\b",with:"",options:.regularExpression).trimmingCharacters(in:.whitespacesAndNewlines)
 return cleaned.isEmpty ? "Audio input" : cleaned
}
let localAliasUID="com.uonknomew.microphone-switch.local-input"
func deviceString(_ id:AudioObjectID,_ selector:AudioObjectPropertySelector) -> String? {
 var a=addr(selector);var value:Unmanaged<CFString>?;var size=UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
 guard AudioObjectGetPropertyData(id,&a,0,nil,&size,&value)==noErr,let value else {return nil}
 return value.takeUnretainedValue() as String
}
func inputs() -> [Mic] {
 var a = addr(kAudioHardwarePropertyDevices); var n:UInt32=0
 guard AudioObjectGetPropertyDataSize(system,&a,0,nil,&n) == noErr else {return []}
 var ids = [AudioDeviceID](repeating:0,count:Int(n)/4)
 guard AudioObjectGetPropertyData(system,&a,0,nil,&n,&ids) == noErr else {return []}
 let mics:[Mic] = ids.compactMap { id in
  var stream = addr(kAudioDevicePropertyStreams,kAudioDevicePropertyScopeInput); var size:UInt32=0
  guard AudioObjectGetPropertyDataSize(id,&stream,0,nil,&size) == noErr, size > 0,
   uint(id,kAudioDevicePropertyDeviceIsAlive) != 0,
   uint(id,kAudioDevicePropertyDeviceCanBeDefaultDevice,kAudioDevicePropertyScopeInput) != 0 else {return nil}
  var name:Unmanaged<CFString>?; var ns = UInt32(MemoryLayout<Unmanaged<CFString>?>.size); var na = addr(kAudioObjectPropertyName)
  guard AudioObjectGetPropertyData(id,&na,0,nil,&ns,&name) == noErr, let name else { return nil }
  let micName = name.takeUnretainedValue() as String
  if isHiddenAudioDevice(micName) { return nil }
  return Mic(id:id,name:micName)
 }
 // The named input wraps one physical mic. Cycle through it once, not twice.
 if let alias=mics.first(where:{deviceString($0.id,kAudioDevicePropertyDeviceUID)==localAliasUID}) {
  var active=addr(kAudioAggregateDevicePropertyActiveSubDeviceList);var bytes:UInt32=0
  _ = AudioObjectGetPropertyDataSize(alias.id,&active,0,nil,&bytes)
  var members=[AudioDeviceID](repeating:0,count:Int(bytes)/4)
  if bytes>0 {_ = AudioObjectGetPropertyData(alias.id,&active,0,nil,&bytes,&members)}
  if members.contains(where:{id in mics.contains(where:{$0.id==id})}) {return mics.filter{$0.id==alias.id || !members.contains($0.id)}}
  return mics.filter{$0.id != alias.id}
 }
 return mics
}
func current() -> AudioDeviceID { uint(system,kAudioHardwarePropertyDefaultInputDevice) }
@discardableResult func choose(_ id: AudioDeviceID) -> OSStatus {
 var a = addr(kAudioHardwarePropertyDefaultInputDevice); var v=id
 return AudioObjectSetPropertyData(system,&a,0,nil,4,&v)
}

// Explicit behind-window blur is needed for a standalone transparent overlay.
final class GlassSurface:NSView {
 let backdrop=NSVisualEffectView();let lens=NSGlassEffectView()
 var cornerRadius:CGFloat=18 {didSet{layer?.cornerRadius=cornerRadius;lens.cornerRadius=cornerRadius;rim.layer?.cornerRadius=cornerRadius}}
 var contentView:NSView? {didSet{oldValue?.removeFromSuperview();if let contentView{contentView.frame=bounds;contentView.autoresizingMask=[.width,.height];addSubview(contentView)}}}
 let rim=NSView()
 override init(frame:NSRect){
  super.init(frame:frame);wantsLayer=true
  // One real Liquid Glass surface plus a crisp rim, so the edge never vanishes over dark content.
  lens.style = .regular;lens.tintColor = NSColor.white.withAlphaComponent(0.05);lens.cornerRadius=18;lens.frame=bounds;lens.autoresizingMask=[.width,.height];addSubview(lens)
  rim.wantsLayer=true;rim.frame=bounds;rim.autoresizingMask=[.width,.height]
  rim.layer?.cornerRadius=18;rim.layer?.cornerCurve = .continuous;rim.layer?.borderWidth=1;rim.layer?.borderColor=NSColor.white.withAlphaComponent(0.28).cgColor
  addSubview(rim)
 }
 required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
}

final class MicWheelView:NSView {
 let names:[String];let rows:[NSView];let band=NSView();let rowHeight:CGFloat;var offset:CGFloat=0;var selected=0
 init(names:[String],width:CGFloat) {
  self.names=names
  let font=NSFont.systemFont(ofSize:12,weight:.medium)
  let lineHeight=names.map{($0 as NSString).boundingRect(with:NSSize(width:max(1,width-80),height:1000),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font]).height}.max() ?? 16
  let itemHeight=max(34,ceil(lineHeight)+16)
  rowHeight=itemHeight
  rows=names.map { name in
   let row=NSView();row.wantsLayer=true
   let icon=NSImageView(frame:NSRect(x:9,y:itemHeight/2-8,width:16,height:16));icon.image=NSImage(systemSymbolName:"mic.fill",accessibilityDescription:nil);row.addSubview(icon)
   let label=NSTextField(wrappingLabelWithString:name);label.font = .systemFont(ofSize:12,weight:.medium);label.maximumNumberOfLines=0;label.frame=NSRect(x:34,y:8,width:width-80,height:itemHeight-16);row.addSubview(label)
   let check=NSImageView(frame:NSRect(x:width-39,y:itemHeight/2-7,width:14,height:14));check.image=NSImage(systemSymbolName:"checkmark",accessibilityDescription:"Selected");check.identifier=NSUserInterfaceItemIdentifier("selectionCheck");row.addSubview(check)
   return row
  }
  super.init(frame:NSRect(x:0,y:0,width:width,height:CGFloat(names.count)*(itemHeight+3)+28));wantsLayer=true;layer?.masksToBounds=true
  band.wantsLayer=true;band.layer?.backgroundColor=NSColor.labelColor.withAlphaComponent(0.09).cgColor;band.layer?.cornerRadius=12;addSubview(band)
  rows.forEach{addSubview($0)}
  let hint=NSTextField(labelWithString:"Release F5 to select");hint.alignment = .center;hint.font = .systemFont(ofSize:9,weight:.medium);hint.textColor = .secondaryLabelColor;hint.frame=NSRect(x:8,y:5,width:width-16,height:13);addSubview(hint)
 }
 required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
 override func layout(){super.layout();drawRows()}
 func setOffset(_ value:CGFloat,selected:Int?=nil){offset=value;self.selected=selected ?? Int(round(value));drawRows()}
 func drawRows(){
  let top=bounds.height-8-rowHeight
  CATransaction.begin();CATransaction.setDisableActions(true)
  band.frame=NSRect(x:7,y:top-offset*(rowHeight+3),width:bounds.width-14,height:rowHeight)
  for (i,row) in rows.enumerated(){
   let frame=NSRect(x:7,y:top-CGFloat(i)*(rowHeight+3),width:bounds.width-14,height:rowHeight)
   if row.frame != frame {row.frame=frame}
   row.subviews.first(where:{$0.identifier?.rawValue=="selectionCheck"})?.isHidden = i != selected
   row.layer?.transform=CATransform3DIdentity
   row.layer?.opacity=i==selected ? 1:0.56
  }
  CATransaction.commit()
 }

}

private func builtInTrackpad() -> IOHIDDevice? {
    // The keyboard is a separate interface under the same product name.
    let match = IOServiceMatching("AppleHIDTransportHIDDevice") as NSMutableDictionary
    match["IOPropertyMatch"] = [
        kIOHIDProductKey: "Apple Internal Keyboard / Trackpad",
        kIOHIDPrimaryUsagePageKey: kHIDPage_GenericDesktop,
        kIOHIDPrimaryUsageKey: kHIDUsage_GD_Mouse,
    ]
    let service = IOServiceGetMatchingService(kIOMainPortDefault, match)
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    return IOHIDDeviceCreate(kCFAllocatorDefault, service)
}

private func overlayIcon(_ symbol: String) -> NSImage? {
    guard symbol == "trackpad" || symbol == "trackpad.slash" else {
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
        NSColor.black.setStroke()
        let outline = NSBezierPath(roundedRect: NSRect(x: 1.4, y: 3, width: 13.2, height: 10), xRadius: 2, yRadius: 2)
        outline.lineWidth = 1.25
        outline.stroke()
        let detail = NSBezierPath()
        detail.lineWidth = 1.25
        detail.lineCapStyle = .round
        if symbol == "trackpad.slash" {
            detail.move(to: NSPoint(x: 3.8, y: 11.3))
            detail.line(to: NSPoint(x: 12.2, y: 4.7))
        } else {
            detail.move(to: NSPoint(x: 6.3, y: 5.1))
            detail.line(to: NSPoint(x: 9.7, y: 5.1))
        }
        detail.stroke()
        return true
    }
    image.isTemplate = true
    return image
}

final class MicrophoneControls: NSObject, NSMenuDelegate {
 var hotkey: EventHotKeyRef?; var panel: NSPanel?; var hide: DispatchWorkItem?
 var glass: GlassSurface?; var overlayContent: NSView?
 var overlayGeneration = 0; var switchGeneration = 0; var requestedInput: AudioDeviceID?
 var escapeHotkey:EventHotKeyRef?
 private var trackpadHotkey: EventHotKeyRef?
 private var seizedTrackpad: IOHIDDevice?
 /// What he last chose with the toggle. Sleep, screen lock and restarts release the capture; this brings it back.
 private let trackpadOffKey = "trackpadOffWanted"
 var held=false;var holdWork:DispatchWorkItem?;var picker:MicWheelView?;var pickerMics:[Mic]=[]
 var pickerOffset:CGFloat=0;var pickerTarget:CGFloat=0;var pickerDisplayLink:CADisplayLink?;var pickerLastFrame:CFTimeInterval=0;var pickerTravel:CGFloat=0;var pickerSafety:DispatchWorkItem?
 var pointerTap:CFMachPort?;var pointerSource:CFRunLoopSource?;var pointerLocked=false;var pointerPosition=CGPoint.zero;var gestureStepped=false;var gestureDirection:CGFloat=0
 var pickerScreen:NSScreen?
 let audioQueue = DispatchQueue(label:"com.uonknomew.microphone-switch.routing",qos:.userInitiated)
 func start() {
  var types=[EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed)),EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyReleased))]
  InstallEventHandler(GetApplicationEventTarget(), { _,event,context in
   guard let context,let event else {return OSStatus(eventNotHandledErr)}
   let controller=Unmanaged<MicrophoneControls>.fromOpaque(context).takeUnretainedValue()
   var hotkeyID=EventHotKeyID()
   _ = GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&hotkeyID)
   let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
   switch hotkeyID.id {
   case 1:
    if pressed { controller.keyDown() } else { controller.keyUp() }
   case 2:
    if pressed { controller.finishPicker(commit: false) }
   case 3:
    if !pressed { controller.toggleTrackpad() }
   case 4:
    if pressed { controller.cycleOutput() }
   default:
    return OSStatus(eventNotHandledErr)
   }
   return noErr
  },2,&types,Unmanaged.passUnretained(self).toOpaque(),nil)
  DistributedNotificationCenter.default().addObserver(self,selector:#selector(requestCycle),name:Notification.Name("com.uonknomew.microphone-switch.cycle"),object:nil)
  DistributedNotificationCenter.default().addObserver(self,selector:#selector(previewOverlay),name:Notification.Name("com.uonknomew.microphone-switch.preview"),object:nil)
  DistributedNotificationCenter.default().addObserver(self,selector:#selector(checkPointerCapability),name:Notification.Name("com.uonknomew.microphone-switch.capture-check"),object:nil)
  DistributedNotificationCenter.default().addObserver(self,selector:#selector(previewPicker),name:Notification.Name("com.uonknomew.microphone-switch.picker-preview"),object:nil)
  setKeys(Feature.on("keyboardTweaks"))
  // a crash while on could have left the remap behind; never touch a mapping this app did not add
  if !keysOn && UserDefaults.standard.bool(forKey: "keysRemapped") { unmap() }
  NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main){[weak self] _ in
   self?.finishPicker(commit:false)
   _ = self?.restoreTrackpad()
  }
  NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.sessionDidResignActiveNotification,object:nil,queue:.main){[weak self] _ in
   self?.finishPicker(commit:false)
   _ = self?.restoreTrackpad()
  }
  NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in if self?.keysOn == true { self?.remap() }; self?.reapplyTrackpadOff() }
  NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.sessionDidBecomeActiveNotification,object:nil,queue:.main) { [weak self] _ in self?.reapplyTrackpadOff() }
  reapplyTrackpadOff()
 }

 /// The F5 / ⌥F5 / moon-key shortcuts and the key remapping they need, switched in Settings ("keyboardTweaks").
 private(set) var keysOn = false
 func setKeys(_ on: Bool) {
  guard on != keysOn else { return }
  keysOn = on
  if on {
   let result = RegisterEventHotKey(UInt32(kVK_F5),0,EventHotKeyID(signature:0x4D494353,id:1),GetApplicationEventTarget(),0,&hotkey)
   mtlog("keyboard tweaks: F5 registration \(result)")
   if result != noErr { show("F5 shortcut unavailable",symbol:"exclamationmark.triangle") }
   let outResult = RegisterEventHotKey(UInt32(kVK_F5),UInt32(optionKey),EventHotKeyID(signature:0x4D494353,id:4),GetApplicationEventTarget(),0,&outputHotkey)
   mtlog("keyboard tweaks: Option-F5 registration \(outResult)")
   // F18 gives the moon key its own shortcut and preserves ordinary Fn-F6.
   let trackpadResult = RegisterEventHotKey(UInt32(kVK_F18), 0, EventHotKeyID(signature:0x4D494353,id:3), GetApplicationEventTarget(), 0, &trackpadHotkey)
   mtlog("keyboard tweaks: F6 registration \(trackpadResult)")
   remap()
  } else {
   finishPicker(commit:false)
   // the key that would bring the trackpad back goes away with this switch, so bring it back now
   if restoreTrackpad() { UserDefaults.standard.set(false, forKey: trackpadOffKey) }
   outputTimer?.invalidate(); outputTimer = nil
   for ref in [hotkey, outputHotkey, trackpadHotkey] { if let ref { UnregisterEventHotKey(ref) } }
   hotkey = nil; outputHotkey = nil; trackpadHotkey = nil
   unmap()
   mtlog("keyboard tweaks: keys off")
  }
 }

 // The built-in keyboard's user key mapping is shared with anything else that remaps keys (hidutil, Karabiner-style
 // tools): add or take out only these two entries and keep everyone else's.
 private static let mappingSrc = "HIDKeyboardModifierMappingSrc", mappingDst = "HIDKeyboardModifierMappingDst"
 private static let dictationToF5: (src: UInt64, dst: UInt64) = (0xC000000CF, 0x70000003E)   // dictation key → F5
 private static let moonToF18: (src: UInt64, dst: UInt64) = (0x10000009B, 0x70000006D)       // moon key → F18
 private static func pair(_ entry: [String: Any]) -> (src: UInt64, dst: UInt64)? {
  guard let s = (entry[mappingSrc] as? NSNumber)?.uint64Value, let d = (entry[mappingDst] as? NSNumber)?.uint64Value else { return nil }
  return (s, d)
 }
 private static func isOurs(_ entry: [String: Any]) -> Bool {
  guard let p = pair(entry) else { return false }
  return [dictationToF5, moonToF18].contains { $0.src == p.src && $0.dst == p.dst }
 }

 func remap() {
  let ours = [Self.dictationToF5] + (trackpadHotkey != nil ? [Self.moonToF18] : [])
  editKeyMapping { current in
   current.filter { e in !Self.isOurs(e) && !ours.contains { $0.src == Self.pair(e)?.src } }
    + ours.map { [Self.mappingSrc: NSNumber(value: $0.src), Self.mappingDst: NSNumber(value: $0.dst)] }
  }
  UserDefaults.standard.set(true, forKey: "keysRemapped")
 }
 func unmap() { editKeyMapping { $0.filter { !Self.isOurs($0) } } }

 private func editKeyMapping(_ change: ([[String: Any]]) -> [[String: Any]]) {
  let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
  let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
  var written = 0
  for service in services where (IOHIDServiceClientCopyProperty(service, kIOHIDProductKey as CFString) as? String) == "Apple Internal Keyboard / Trackpad" {
   let current = IOHIDServiceClientCopyProperty(service, "UserKeyMapping" as CFString) as? [[String: Any]] ?? []
   let next = change(current)
   if (next as NSArray) != (current as NSArray), IOHIDServiceClientSetProperty(service, "UserKeyMapping" as CFString, next as CFArray) { written += 1 }
  }
  withExtendedLifetime(client) {}
  if written > 0 { mtlog("keyboard tweaks: key mapping updated on \(written) service(s)") }
 }
 @objc private func toggleTrackpad() {
    if seizedTrackpad != nil {
        if restoreTrackpad() {
            UserDefaults.standard.set(false, forKey: trackpadOffKey)
            show("Trackpad on", symbol: "trackpad")
        } else {
            show("Couldn’t turn on trackpad", symbol: "exclamationmark.triangle")
        }
        return
    }

    if Feature.on("trackpadNeedsMouse") && !hasExternalMouse() {
        show("Connect a mouse first", symbol: "computermouse")
        return
    }
    guard let device = builtInTrackpad() else {
        show("Built-in trackpad unavailable", symbol: "exclamationmark.triangle")
        return
    }
    let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
    guard result == kIOReturnSuccess else {
        print("Trackpad capture failed: \(result)"); fflush(stdout)
        show("Couldn’t turn off trackpad", symbol: "exclamationmark.triangle")
        return
    }
    seizedTrackpad = device
    watchPointer()
    UserDefaults.standard.set(true, forKey: trackpadOffKey)
    mtlog("keyboard tweaks: built-in trackpad off")
    show("Trackpad off", symbol: "trackpad.slash")
 }

 /// While the trackpad is off and a mouse is required, unplugging that mouse brings the trackpad back.
 private var pointerWatch: DispatchWorkItem?
 private func watchPointer() {
    pointerWatch?.cancel()   // one loop, however often the trackpad was switched
    let check = DispatchWorkItem { [weak self] in
        guard let self, self.seizedTrackpad != nil else { return }
        if Feature.on("trackpadNeedsMouse") && !self.hasExternalMouse() && self.restoreTrackpad() { return }
        self.watchPointer()
    }
    pointerWatch = check
    DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: check)
 }

 /// Turns the trackpad off again after sleep, lock or a restart released it. Whether that needs another
 /// mouse connected is a switch in Settings, on by default.
 /// Retries while the device comes back after wake.
 private func reapplyTrackpadOff(attempt: Int = 0) {
    guard keysOn, UserDefaults.standard.bool(forKey: trackpadOffKey), seizedTrackpad == nil else { return }
    if !Feature.on("trackpadNeedsMouse") || hasExternalMouse(), let device = builtInTrackpad(),
       IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice)) == kIOReturnSuccess {
        seizedTrackpad = device
        watchPointer()
        mtlog("keyboard tweaks: built-in trackpad off again")
        return
    }
    guard attempt < 10 else { mtlog("keyboard tweaks: trackpad left on (no other mouse, or capture failed)"); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.reapplyTrackpadOff(attempt: attempt + 1) }
 }

 private func hasExternalMouse() -> Bool {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatching(manager, [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse] as CFDictionary)
    let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
    return devices.contains {
        let transport = IOHIDDeviceGetProperty($0, kIOHIDTransportKey as CFString) as? String ?? ""
        return transport == "USB" || transport.hasPrefix("Bluetooth")
    }
 }

 private func restoreTrackpad() -> Bool {
    guard let device = seizedTrackpad else { return true }
    let result = IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    guard result == kIOReturnSuccess else {
        print("Trackpad release failed: \(result)"); fflush(stdout)
        return false
    }
    seizedTrackpad = nil
    mtlog("keyboard tweaks: built-in trackpad on")
    return true
 }

 func menuNeedsUpdate(_ menu:NSMenu) {
  menu.removeAllItems(); let heading=NSMenuItem(title:"Microphone · F5 to cycle",action:nil,keyEquivalent:""); menu.addItem(heading)
  let selected=current()
  for mic in inputs() { let item=NSMenuItem(title:displayName(mic.name),action:#selector(selectMic(_:)),keyEquivalent:"");item.target=self;item.representedObject=NSNumber(value:mic.id);item.state = mic.id == selected ? .on : .off;menu.addItem(item) }
  guard keysOn || seizedTrackpad != nil else { return }
  menu.addItem(.separator())
  let trackpad = NSMenuItem(title: seizedTrackpad == nil ? "Turn Trackpad Off" : "Turn Trackpad On", action: #selector(toggleTrackpad), keyEquivalent: "")
  trackpad.target = self
  menu.addItem(trackpad)
 }
 @objc func selectMic(_ sender:NSMenuItem) { if let id=sender.representedObject as? NSNumber,let mic=inputs().first(where:{$0.id==id.uint32Value}) { switchTo(mic) } }
 @objc func previewOverlay() { show(displayName(inputs().first(where: {$0.id == current()})?.name ?? "No input"),duration:8) }
 @objc func requestCycle() {cycle()}
 func cycle() {
  print("Cycle requested");fflush(stdout)
  let mics=inputs(); guard !mics.isEmpty else {show("No microphones available",symbol:"mic.slash");return}
  if mics.count==1 { show(displayName(mics[0].name));return }
  let index=mics.firstIndex(where:{$0.id == (requestedInput ?? current())}) ?? -1
  switchTo(mics[(index+1)%mics.count])
 }
 func switchTo(_ mic:Mic) {
  switchGeneration += 1
  let generation = switchGeneration
  requestedInput = mic.id
  // Present the requested destination immediately, before Core Audio can block.
  show(displayName(mic.name))
  audioQueue.async { [weak self] in
   let result = choose(mic.id)
   DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak self] in
    guard let self, self.switchGeneration == generation else {return}
    self.requestedInput = nil
    if result != noErr {
     self.show("Couldn’t switch microphone",symbol:"exclamationmark.triangle")
    } else if current() != mic.id {
     self.show("Microphone change didn’t stick",symbol:"exclamationmark.triangle")
    }
    print("Microphone routing verified: \(result == noErr && current() == mic.id)");fflush(stdout)
   }
  }
 }
 func keyDown(){
  guard !held else{return};held=true
  let mics=inputs();guard !mics.isEmpty else{show("No audio inputs");return}
  let index=mics.firstIndex(where:{$0.id == (requestedInput ?? current())}) ?? -1
  let next=mics[(index+1)%mics.count]
  // Show instantly; committing waits for tap release or the held-wheel selection.
  _ = next
  show(displayName(mics.first(where:{$0.id == (requestedInput ?? current())})?.name ?? next.name))
  let work=DispatchWorkItem{[weak self] in guard let self,self.held else{return};self.openPicker(capture:true)}
  holdWork=work;DispatchQueue.main.asyncAfter(deadline:.now()+0.22,execute:work)
 }
 func keyUp(){guard held else{return};held=false;holdWork?.cancel();holdWork=nil;if picker != nil{finishPicker(commit:true)}else{cycle()}}
 func screenForOverlay()->NSScreen? {pickerScreen ?? NSScreen.screens.first(where:{NSMouseInRect(NSEvent.mouseLocation,$0.frame,false)}) ?? NSScreen.main}
 func notchRect(_ screen:NSScreen)->NSRect? {
  guard let number=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,CGDisplayIsBuiltin(number.uint32Value) != 0,screen.safeAreaInsets.top>0 else{return nil}
  let left=screen.auxiliaryTopLeftArea,right=screen.auxiliaryTopRightArea
  let width=max(120,(right?.minX ?? screen.frame.midX+90)-(left?.maxX ?? screen.frame.midX-90))
  return NSRect(x:screen.frame.midX-width/2,y:screen.frame.maxY-screen.safeAreaInsets.top+4,width:width,height:screen.safeAreaInsets.top-4)
 }
 func overlayFrame(width:CGFloat,height:CGFloat,screen:NSScreen)->NSRect {
  let top=notchRect(screen) != nil ? screen.frame.maxY-screen.safeAreaInsets.top-6 : screen.visibleFrame.maxY-10
  return NSRect(x:screen.frame.midX-width/2,y:top-height,width:width,height:height)
 }
 func canvasFrame(_ screen:NSScreen,width:CGFloat)->NSRect {
  let font=NSFont.systemFont(ofSize:12,weight:.medium)
  let longest=inputs().map{textWidth(displayName($0.name),font)+76}.max() ?? 300
  let w=min(screen.visibleFrame.width-16,max(400,width+16,longest))
  let top=notchRect(screen) != nil ? screen.frame.maxY : screen.visibleFrame.maxY
  return NSRect(x:screen.frame.midX-w/2,y:top-400,width:w,height:440)
 }
 func localFrame(_ frame:NSRect,in panel:NSPanel)->NSRect {frame.offsetBy(dx:-panel.frame.minX,dy:-panel.frame.minY)}
 @objc func previewPicker(){openPicker(capture:false);DispatchQueue.main.asyncAfter(deadline:.now()+7){[weak self] in self?.finishPicker(commit:false)}}
 func openPicker(capture:Bool){
  guard picker == nil,let screen=screenForOverlay() else{return}
  let mics=inputs();guard !mics.isEmpty else{return}
  pickerScreen=screen;pickerMics=mics
  let names=mics.map{displayName($0.name)}
  let font=NSFont.systemFont(ofSize:12,weight:.medium)
  let width=min((names.map{textWidth($0,font)}.max() ?? 150)+86,screen.visibleFrame.width-32)
  let wheel=MicWheelView(names:names,width:width)
  pickerTarget=CGFloat(mics.firstIndex(where:{$0.id == (requestedInput ?? current())}) ?? 0);pickerOffset=pickerTarget;wheel.setOffset(pickerOffset)
  if panel == nil || panel?.isVisible != true {show(names[Int(pickerTarget)],duration:20)}
  hide?.cancel();overlayGeneration += 1
  guard let p=panel,let effect=glass else{return}
  let old=overlayContent;old?.removeFromSuperview();overlayContent=wheel;picker=wheel
  wheel.alphaValue=0;effect.contentView?.addSubview(wheel)
  let frame=overlayFrame(width:width,height:wheel.bounds.height,screen:screen)
  NSAnimationContext.runAnimationGroup({ctx in
   ctx.duration=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.1:0.46;ctx.timingFunction=CAMediaTimingFunction(controlPoints:0.18,0.85,0.2,1)
   effect.animator().frame=self.localFrame(frame,in:p);old?.animator().alphaValue=0;wheel.animator().alphaValue=1
  },completionHandler:{old?.removeFromSuperview()})
  pickerTravel=0;pickerLastFrame=0
  let displayLink=screen.displayLink(target:self,selector:#selector(animatePicker(_:)))
  displayLink.preferredFrameRateRange=CAFrameRateRange(minimum:Float(min(60,screen.maximumFramesPerSecond)),maximum:Float(screen.maximumFramesPerSecond),preferred:Float(screen.maximumFramesPerSecond))
  displayLink.add(to:.main,forMode:.common);pickerDisplayLink=displayLink
  if capture {
   _ = RegisterEventHotKey(UInt32(kVK_Escape),0,EventHotKeyID(signature:0x4D494353,id:2),GetApplicationEventTarget(),0,&escapeHotkey)
   if !capturePointer() {
    finishPicker(commit:false)
    show("Pointer capture needs permission",symbol:"exclamationmark.triangle")
    print("POINTER_CAPTURE_PERMISSION_NEEDED");fflush(stdout)
    return
   }
   let safety=DispatchWorkItem{[weak self] in self?.finishPicker(commit:false)};pickerSafety=safety;DispatchQueue.main.asyncAfter(deadline:.now()+15,execute:safety)
  }
 }
 @objc func animatePicker(_ link:CADisplayLink){
  guard let wheel=picker else{return}
  let dt=pickerLastFrame==0 ? 1.0/Double(max(60,pickerScreen?.maximumFramesPerSecond ?? 60)) : min(0.05,link.timestamp-pickerLastFrame)
  pickerLastFrame=link.timestamp
  if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion{pickerOffset=pickerTarget}else{pickerOffset += (pickerTarget-pickerOffset)*CGFloat(1-exp(-dt/0.045))}
  if abs(pickerTarget-pickerOffset)<0.001{pickerOffset=pickerTarget}
  wheel.setOffset(pickerOffset,selected:Int(pickerTarget))
 }
 func movePicker(_ event:NSEvent){
  guard picker != nil else{return}
  if event.type == .scrollWheel {
   // A trackpad swipe is a single deliberate step; inertial momentum never chooses a mic.
   guard event.momentumPhase.isEmpty else{return}
   if event.phase.contains(.began) {pickerTravel=0;gestureStepped=false;gestureDirection=0}
   if event.phase.contains(.ended) || event.phase.contains(.cancelled) {pickerTravel=0;gestureStepped=false;return}
   let delta = -event.scrollingDeltaY
   if event.hasPreciseScrollingDeltas {
    if gestureStepped {return}
    pickerTravel += delta
    if abs(pickerTravel)>=16 {stepPicker(pickerTravel>0 ? 1:-1);gestureStepped=true;pickerTravel=0}
   } else if abs(delta)>0 {stepPicker(delta>0 ? 1:-1)}
  } else {
   guard [.mouseMoved,.leftMouseDragged,.rightMouseDragged,.otherMouseDragged].contains(event.type) else{return}
   pickerTravel += event.deltaY
   if abs(pickerTravel)>=36 {stepPicker(pickerTravel>0 ? 1:-1);pickerTravel=0}
  }
 }
 func stepPicker(_ direction:CGFloat){
  let next=max(0,min(CGFloat(pickerMics.count-1),pickerTarget+direction))
  if next != pickerTarget {pickerTarget=next;NSHapticFeedbackManager.defaultPerformer.perform(.alignment,performanceTime:.now)}
 }
 @objc func checkPointerCapability() {
  let result = capturePointer()
  releasePointer()
  print("Pointer interception available in running helper: \(result)")
  if seizedTrackpad == nil, let device = builtInTrackpad() {
   let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
   let closeResult = openResult == kIOReturnSuccess ? IOHIDDeviceClose(device, 0) : openResult
   mtlog("keyboard tweaks: trackpad access=\(openResult == 0 && closeResult == 0), mic picker access=\(result)")
  }
  fflush(stdout)
 }
 func capturePointer()->Bool {
  pointerPosition=CGEvent(source:nil)?.location ?? .zero
  let kinds:[CGEventType]=[.mouseMoved,.leftMouseDragged,.rightMouseDragged,.otherMouseDragged,.scrollWheel,.leftMouseDown,.leftMouseUp,.rightMouseDown,.rightMouseUp,.otherMouseDown,.otherMouseUp]
  let mask=kinds.reduce(CGEventMask(0)){$0 | (CGEventMask(1) << $1.rawValue)}
  let callback:CGEventTapCallBack={_,type,event,context in
   guard let context else{return Unmanaged.passUnretained(event)}
   let owner=Unmanaged<MicrophoneControls>.fromOpaque(context).takeUnretainedValue()
   if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {if let tap=owner.pointerTap{CGEvent.tapEnable(tap:tap,enable:true)};return Unmanaged.passUnretained(event)}
   guard owner.picker != nil else{return Unmanaged.passUnretained(event)}
   if let nsEvent=NSEvent(cgEvent:event){owner.movePicker(nsEvent)}
   if type != .scrollWheel {CGWarpMouseCursorPosition(owner.pointerPosition)}
   return nil
  }
  let context=Unmanaged.passUnretained(self).toOpaque()
  guard let tap=CGEvent.tapCreate(tap:.cghidEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest:mask,callback:callback,userInfo:context) ?? CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest:mask,callback:callback,userInfo:context) else{return false}
  pointerTap=tap
  let source=CFMachPortCreateRunLoopSource(kCFAllocatorDefault,tap,0);pointerSource=source
  CFRunLoopAddSource(CFRunLoopGetMain(),source,.commonModes)
  CGEvent.tapEnable(tap:tap,enable:true)
  let result=CGAssociateMouseAndMouseCursorPosition(0);pointerLocked = result == .success
  print("Pointer interception active; decoupling succeeded: \(pointerLocked)");fflush(stdout)
  return true
 }
 func releasePointer(){
  if let escape=escapeHotkey{UnregisterEventHotKey(escape);escapeHotkey=nil}
  if let tap=pointerTap{CGEvent.tapEnable(tap:tap,enable:false);CFMachPortInvalidate(tap)};pointerTap=nil
  if let source=pointerSource{CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes)};pointerSource=nil
  if pointerLocked {CGAssociateMouseAndMouseCursorPosition(1);pointerLocked=false}
  // No cursor hiding or relocation: it stays visibly at its original position.
 }
 func finishPicker(commit:Bool){
  held=false;holdWork?.cancel();holdWork=nil;pickerSafety?.cancel();pickerSafety=nil
  pickerDisplayLink?.invalidate();pickerDisplayLink=nil;releasePointer()
  guard picker != nil else{return}
  let index=max(0,min(pickerMics.count-1,Int(round(pickerTarget))))
  let chosen=pickerMics[index];picker=nil
  if commit{switchTo(chosen)}else{show(displayName(inputs().first(where:{$0.id==current()})?.name ?? "Audio input"))}
  pickerScreen=nil;pickerMics=[]
 }
 func stop(){
  releasePointer()
  _ = restoreTrackpad()
  if keysOn { unmap() }   // the keys go back to what macOS does while Mac Tweaks isn't running
 }
 func show(_ text:String,symbol:String="mic.fill",duration:Double=1.5) {
  hide?.cancel()
  overlayGeneration += 1
  let generation = overlayGeneration
  guard let screen=screenForOverlay() else {return}
  let font = NSFont.systemFont(ofSize:12,weight:.medium)
  let textWidth = textWidth(text,font)
  let textInset: CGFloat = 38
  let width = min(textWidth + textInset + 16,screen.visibleFrame.width - 32)
  let labelWidth = max(1, width - textInset - 16)
  let textBounds=(text as NSString).boundingRect(with:NSSize(width:labelWidth,height:1000),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font])
  let height:CGFloat = max(36,ceil(textBounds.height)+24)
  let frame = overlayFrame(width:width,height:height,screen:screen)
  let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  let timing = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
  let p:NSPanel
  let effect:GlassSurface
  let appearing = panel == nil || panel?.isVisible != true
  if let existing=panel,let existingGlass=glass {
   p=existing;effect=existingGlass
  } else {
   p=NSPanel(contentRect:canvasFrame(screen,width:width),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
   p.isOpaque=false;p.backgroundColor = .clear;p.level = .statusBar;p.ignoresMouseEvents=true;p.hasShadow=false;p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
   effect=GlassSurface(frame:localFrame(frame,in:p));effect.cornerRadius=18;effect.wantsLayer=true
   effect.autoresizingMask=[]
   let container=NSView(frame:effect.bounds);container.wantsLayer=true;container.autoresizingMask=[.width,.height];effect.contentView=container
   let canvas=NSView(frame:NSRect(origin:.zero,size:p.frame.size));canvas.wantsLayer=true;canvas.addSubview(effect);p.contentView=canvas;panel=p;glass=effect
  }
  let content = NSView(frame:NSRect(x:0,y:0,width:width,height:height));content.wantsLayer=true
  let icon=NSImageView(frame:NSRect(x:12,y:(height-16)/2,width:16,height:16));icon.image=overlayIcon(symbol);icon.contentTintColor = .labelColor;content.addSubview(icon)
  let label=NSTextField(wrappingLabelWithString:text);label.font=font;label.alignment = .left;label.maximumNumberOfLines=0;label.frame=NSRect(x:textInset,y:(height-(ceil(textBounds.height)+4))/2,width:labelWidth,height:ceil(textBounds.height)+4);content.addSubview(label)
  let previous=overlayContent
  effect.contentView?.addSubview(content)
  overlayContent=content
  let canvas=canvasFrame(screen,width:width)
  if p.frame != canvas {p.setFrame(canvas,display:false)}
  if appearing {
   previous?.removeFromSuperview()
   effect.frame=localFrame(reduceMotion ? frame : (notchRect(screen) ?? frame.offsetBy(dx:0,dy:6)),in:p)
   p.alphaValue=0;p.orderFrontRegardless()
   NSAnimationContext.runAnimationGroup { context in
    context.duration=reduceMotion ? 0.1 : 0.38;context.timingFunction=timing
    p.animator().alphaValue=1
    effect.animator().frame=self.localFrame(frame,in:p)
   }
  } else {
   content.alphaValue=0
 
   NSAnimationContext.runAnimationGroup({ context in
    context.duration=reduceMotion ? 0.1 : 0.34;context.timingFunction=timing
    p.animator().alphaValue=1
    effect.animator().frame=self.localFrame(frame,in:p)
    previous?.animator().alphaValue=0

    content.animator().alphaValue=1
    content.animator().setFrameOrigin(.zero)
   },completionHandler:{ previous?.removeFromSuperview() })
  }
  let work=DispatchWorkItem { [weak self,weak p] in
   guard let self,let p,self.overlayGeneration == generation else {return}
   NSAnimationContext.runAnimationGroup({ context in
    context.duration=reduceMotion ? 0.1 : 0.34;context.timingFunction=timing
    p.animator().alphaValue=0
    if !reduceMotion,let effect=self.glass {effect.animator().frame=self.notchRect(screen).map{self.localFrame($0,in:p)} ?? effect.frame.offsetBy(dx:0,dy:4)}
   },completionHandler:{ [weak self,weak p] in
    guard let self,self.overlayGeneration == generation else {return}
    p?.orderOut(nil)
   })
  }
  hide=work;DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:work)
 }

}


// Option-F5: step through sound outputs; the switch happens when Option is released.
var outputHotkey: EventHotKeyRef?
private var outputChoices: [Mic] = []
private var outputIndex = 0
private var outputTimer: Timer?

func outputs() -> [Mic] {
 var a = addr(kAudioHardwarePropertyDevices); var n:UInt32=0
 guard AudioObjectGetPropertyDataSize(system,&a,0,nil,&n) == noErr else {return []}
 var ids = [AudioDeviceID](repeating:0,count:Int(n)/4)
 guard AudioObjectGetPropertyData(system,&a,0,nil,&n,&ids) == noErr else {return []}
 return ids.compactMap { id in
  var stream = addr(kAudioDevicePropertyStreams,kAudioDevicePropertyScopeOutput); var size:UInt32=0
  guard AudioObjectGetPropertyDataSize(id,&stream,0,nil,&size) == noErr, size > 0,
   uint(id,kAudioDevicePropertyDeviceIsAlive) != 0,
   uint(id,kAudioDevicePropertyDeviceCanBeDefaultDevice,kAudioDevicePropertyScopeOutput) != 0,
   let name = deviceString(id,kAudioObjectPropertyName), !isHiddenAudioDevice(name) else {return nil}
  // Skip hidden aggregate/multi-output helpers (CoreAudio flags them as not-for-default or hidden).
  if uint(id,kAudioDevicePropertyDeviceCanBeDefaultSystemDevice,kAudioDevicePropertyScopeOutput) == 0 {return nil}
  return Mic(id:id,name:name)
 }
}
func currentOutput() -> AudioDeviceID { uint(system,kAudioHardwarePropertyDefaultOutputDevice) }
func setOutput(_ id: AudioDeviceID) {
 var v = id
 for sel in [kAudioHardwarePropertyDefaultOutputDevice,kAudioHardwarePropertyDefaultSystemOutputDevice] {
  var a = addr(sel); _ = AudioObjectSetPropertyData(system,&a,0,nil,4,&v)
 }
}

extension MicrophoneControls {
 func cycleOutput() {
  if outputTimer == nil {
   let list = outputs()
   guard !list.isEmpty else { return }
   outputChoices = list
   outputIndex = list.firstIndex(where:{$0.id == currentOutput()}) ?? 0
   let timer = Timer(timeInterval:1.0/30,repeats:true){ [weak self] _ in
    if !NSEvent.modifierFlags.contains(.option) { self?.finishOutput() }
   }
   outputTimer = timer
   RunLoop.main.add(timer,forMode:.common)
  }
  guard outputChoices.count > 1 else { show(outputChoices.first?.name ?? "No output",symbol:"speaker.wave.2.fill"); finishOutput(); return }
  outputIndex = (outputIndex + 1) % outputChoices.count
  show(outputChoices[outputIndex].name,symbol:"speaker.wave.2.fill",duration:60)
 }
 func finishOutput() {
  outputTimer?.invalidate(); outputTimer = nil
  guard outputChoices.indices.contains(outputIndex) else { return }
  let chosen = outputChoices[outputIndex]
  if chosen.id != currentOutput() { setOutput(chosen.id) }
  mtlog("keyboard tweaks: sound output \(chosen.name)")
  show(chosen.name,symbol:"speaker.wave.2.fill")
 }
}

// For the settings window.
extension MicrophoneControls {
    var trackpadOff: Bool { seizedTrackpad != nil }
    func flipTrackpad() { toggleTrackpad() }
}
