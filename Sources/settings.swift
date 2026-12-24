import SwiftUI
import AppKit
import ServiceManagement
import Carbon.HIToolbox

// MARK: - Settings window
// Laid out like System Settings: a sidebar of groups, each page a header (icon, name, one line on what it is for)
// over grouped rows, one row per tweak with what it does in plain words.

#if PERSONAL
let mouseHelper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/yenkee")
#endif
let repoURL = URL(string: "https://github.com/uonknomew/mac-tweaks")!

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, clips, menubar, windows, dock, switcher, launcher, mouse, sound, files, extras
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .windows: "Windows & Tabs"
        case .clips: "Clipboard"
        case .menubar: "Menu Bar"
        case .dock: "Dock"
        case .switcher: "App Switcher"
        case .launcher: "Launcher"
        case .mouse: "Mouse & Keys"
        case .sound: "Sound"
        case .files: "Files & Apps"
        case .extras: "Integrations"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .windows: "macwindow.on.rectangle"
        case .clips: "list.clipboard.fill"
        case .menubar: "menubar.rectangle"
        case .dock: "dock.rectangle"
        case .switcher: "rectangle.stack.fill"
        case .launcher: "magnifyingglass"
        case .mouse: "computermouse.fill"
        case .sound: "speaker.wave.2.fill"
        case .files: "folder.fill"
        case .extras: "puzzlepiece.extension.fill"
        }
    }
    var color: Color {
        switch self {
        case .general: Color(red:0.31,green:0.49,blue:0.76)
        case .windows: .blue
        case .clips: .mint
        case .menubar: Color(red:0.81,green:0.33,blue:0.47)
        case .dock: .indigo
        case .switcher: .purple
        case .launcher: .pink
        case .mouse: Color(red:0.02,green:0.72,blue:0.78)
        case .sound: .red
        case .files: Color(red: 0.16, green: 0.56, blue: 0.98)
        case .extras: .orange
        }
    }
    /// What the sidebar search matches besides the title.
    var keywords: String {
        switch self {
        case .general: "accessibility login version log"
        case .clips: "clips clipboard history paste copy animation curve"
        case .menubar: "valance menu bar icons hide chevron notification center"
        case .windows: "close quit hover mission control cmd w q rectangle snap maximize center safari finder tab overview screenshot toolbar"
        case .dock: "dock edge side display monitor gap hidden autohide"
        case .switcher: "command tab cmd tab switcher cursor display"
        case .launcher: "launcher spotlight raycast search emoji calculator currency weather time shortcut"
        case .mouse: "mouse side buttons gesture zoom rotate ring logi play pause media key microphone trackpad palm rejection typing games f5"
        case .sound: "microphone input airpods bluetooth headphones iphone audio usb"
        case .files: "downloads icloud sync uninstall leftovers trash game mode rocket"
        case .extras: "discord presence altserver altstore touch id spotify spicetify beat"
        }
    }
    var blurb: String {
        switch self {
        case .general: "Mac Tweaks lives in the menu bar. Most tweaks need Accessibility, which macOS asks you to allow once; a few ask for more when you switch them on."
        case .clips: "Everything you copy, one shortcut away."
        case .menubar: "Hide the icons you rarely need behind a chevron."
        case .windows: "Close what you point at, glide windows into place and tidy up tabs."
        case .dock: "Keep the Dock where you want it on every display."
        case .switcher: "A ⌘Tab switcher that opens where you are looking."
        case .launcher: "Apps, files, emoji, sums and quick answers from one bar."
        case .mouse: "Make side buttons, gesture buttons and media keys do more."
        case .sound: "Pick your microphone and keep AirPods sounding right."
        case .files: "Housekeeping that happens on its own."
        case .extras: "Small bridges to other apps."
        }
    }
}

struct TweakIcon: View {
    let symbol: String, color: Color, size: CGFloat
    var body: some View {

        let tile = RoundedRectangle(cornerRadius:size*0.265,style:.continuous)
        tile.fill(color.gradient)
            .overlay(tile.fill(LinearGradient(colors:[.white.opacity(0.27), .clear, .black.opacity(0.18)],startPoint:.topLeading,endPoint:.bottomTrailing)))
            .overlay(tile.strokeBorder(LinearGradient(colors:[.white.opacity(0.65),.white.opacity(0.08)],startPoint:.top,endPoint:.bottom),lineWidth:0.8))
            .frame(width:size,height:size)
            .overlay {
                Image(systemName:symbol).font(.system(size:size*0.55,weight:.semibold))
                    .foregroundStyle(.white).shadow(color:.black.opacity(0.22),radius:1,y:1)
            }
            .shadow(color:color.opacity(size>30 ? 0.38:0.16),radius:size*0.15,y:size*0.08)
    }
}

/// Everything the window shows, read from the running tweaks. Refreshed once a second while open.
final class SettingsModel: ObservableObject {
    unowned let app: App
    @Published var tick = 0
    private var timer: Timer?
    init(app: App) { self.app = app }

    func startRefreshing() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick += 1 }
    }
    func stopRefreshing() { timer?.invalidate(); timer = nil }

    /// A switch backed by a plain on/off key.
    /// The development snapshot only looks: nothing it draws may write the owner's settings.
    func write(_ f: () -> Void) { if !snapshotting { f() } }

    func key(_ k: String, after: ((Bool) -> Void)? = nil) -> Binding<Bool> {
        Binding(get: { _ = self.tick; return Feature.on(k) }, set: { v in
            guard v != Feature.on(k) else { return }
            self.write { Feature.set(k, v); after?(v) }; self.objectWillChange.send()
        })
    }
    /// A switch backed by a tweak's own `enabled` property.
    func bind(_ get: @escaping () -> Bool, _ set: @escaping (Bool) -> Void) -> Binding<Bool> {
        Binding(get: { _ = self.tick; return get() }, set: { v in
            guard v != get() else { return }
            self.write { set(v) }; self.objectWillChange.send()
        })
    }

    var accessibility: Bool { _ = tick; return AXIsProcessTrusted() }

    var openAtLogin: Bool {
        _ = tick
        if FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/com.uonknomew.mactweaks.plist") { return true }
        return SMAppService.mainApp.status == .enabled
    }
    var launchAgentManaged: Bool { FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/com.uonknomew.mactweaks.plist") }
    func setOpenAtLogin(_ on: Bool) {
        guard !snapshotting, on != openAtLogin else { return }
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { mtlog("open at login: \(error.localizedDescription)") }
        objectWillChange.send()
    }

    var discordIDs: [String: String] { UserDefaults.standard.dictionary(forKey: "discordClientIDs") as? [String: String] ?? [:] }
    /// Changes one app's ID and nothing else; an unchanged field never writes.
    func setDiscordID(_ key: String, _ value: String) {
        var d = discordIDs
        let v = value.trimmingCharacters(in: .whitespaces)
        guard (d[key] ?? "") != v else { return }
        if v.isEmpty { d[key] = nil } else { d[key] = v }
        write { UserDefaults.standard.set(d, forKey: "discordClientIDs") }
        objectWillChange.send()
    }
}

// MARK: rows

struct TweakRow<Extra: View>: View {
    let title: String
    let detail: String
    var needs: String? = nil
    var status: String? = nil
    @Environment(\.accessibilityReduceMotion) var still
    @Binding var on: Bool
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $on) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size:14,weight:.semibold))
                    Text(detail).font(.system(size:13)).lineSpacing(1.5).foregroundStyle(Color.tweakDetail).fixedSize(horizontal: false, vertical: true)
                    if let needs {
                        HStack(spacing: 4) { Image(systemName: "info.circle"); Text(needs) }.font(.caption).foregroundStyle(Color.tweakDetail)
                    }
                    if on, let status, !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(Color.tweakDetail).lineLimit(2)
                    }
                }
            }
            .toggleStyle(SettingsSwitch())
            if on { extra().transition(.opacity.combined(with:.move(edge:.top))) }
        }
        .padding(.vertical, 2)
        .animation(still ? nil : .smooth(duration:0.24),value:on)
    }
}

extension TweakRow where Extra == EmptyView {
    init(title: String, detail: String, needs: String? = nil, status: String? = nil, on: Binding<Bool>) {
        self.init(title: title, detail: detail, needs: needs, status: status, on: on, extra: { EmptyView() })
    }
}

struct PageHeader: View {
    let page: SettingsPage
    var body: some View {

        HStack(spacing:15) {
            TweakIcon(symbol:page.symbol,color:page.color,size:50)
            VStack(alignment:.leading,spacing:4) {
                Text(page.title).font(.system(size:23,weight:.bold,design:.rounded))
                Text(page.blurb).font(.system(size:13)).foregroundStyle(Color.tweakDetail)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(.top,10).padding(.bottom,5)
    }
}

struct KeyCaps: View {
    let label: String
    var body: some View {
        Text(label).font(.system(.callout, design: .rounded).weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

// MARK: pages

struct SettingsView: View {
    @ObservedObject var m: SettingsModel
    @State var page: SettingsPage?
    @Environment(\.accessibilityReduceMotion) var still
    @Namespace var nav
    @State var search = ""
    @State private var hoveredPage: SettingsPage?
    var pages: [SettingsPage] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? SettingsPage.allCases : SettingsPage.allCases.filter { ($0.title + " " + $0.blurb + " " + $0.keywords).lowercased().contains(q) }
    }
    init(m: SettingsModel, page: SettingsPage = .general) { self.m = m; _page = State(initialValue: page) }

    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(Color.tweakDetail)
                    TextField("Search",text:$search).textFieldStyle(.plain)
                    if !search.isEmpty { Button { search="" } label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain) }
                }.padding(.horizontal,12).frame(height:32).glassEffect(.regular,in:.capsule)
                ScrollView {
                    VStack(spacing:3) {
                        ForEach(pages) { p in
                            Button { page=p } label:{
                                HStack(spacing:10) {
                                    TweakIcon(symbol:p.symbol,color:p.color,size:23)
                                    Text(p.title).font(.system(size:13.5,weight:page == p ? .semibold:.medium))
                                    Spacer()
                                }.padding(.horizontal,10).frame(height:38).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .foregroundStyle(page == p ? Color.white:Color.primary)
                            .onHover { inside in
                                if inside { hoveredPage=p } else if hoveredPage == p { hoveredPage=nil }
                            }
                            .accessibilityAddTraits(page == p ? .isSelected:[])
                            .background {
                                if page == p {
                                    RoundedRectangle(cornerRadius:12,style:.continuous)
                                        .fill(LinearGradient(colors:[Color(red:0.05,green:0.42,blue:0.88),Color(red:0.19,green:0.29,blue:0.84)],startPoint:.leading,endPoint:.trailing))
                                        .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(.white.opacity(0.25)))
                                        .shadow(color:.blue.opacity(0.25),radius:5,y:2)
                                        .matchedGeometryEffect(id:"page",in:nav)
                                } else if hoveredPage == p {
                                    RoundedRectangle(cornerRadius:12).fill(p.color.opacity(0.19))
                                }
                            }
                        }
                    }.padding(.vertical,4)
                }
            }.padding(.horizontal,14).padding(.top,12).frame(width:220)
            .background(Color.indigo.opacity(0.105).ignoresSafeArea())
            .animation(still ? nil : .easeOut(duration:0.12),value:hoveredPage)
            .onChange(of: search) { if let f=pages.first,!pages.contains(page ?? .general) { page=f } }
            Divider()
            let p = page ?? .general
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    PageHeader(page:p)
                    content(p)
                }.padding(.horizontal,22).padding(.bottom,26)
            }
            .scrollContentBackground(.hidden)
            .buttonStyle(.glass)
            .transition(still ? .opacity : .opacity.combined(with:.offset(y:10)))
            .frame(maxWidth:.infinity)
            .id(p)
        }
        .frame(minWidth: 710, minHeight: 510)
        .tint(Color(red:0.04,green:0.53,blue:0.98))
        .background(SettingsSurface(accent:(page ?? .general).color).ignoresSafeArea())
        .animation(still ? nil : .smooth(duration:0.28),value:page)
        .animation(still ? nil : .smooth(duration:0.18),value:search)
    }

    @ViewBuilder func content(_ p: SettingsPage) -> some View {
        let a = m.app
        switch p {
        case .general:
            TweakSection {
                Toggle(isOn: Binding(get: { m.openAtLogin }, set: { m.setOpenAtLogin($0) })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Open at login")
                        if m.launchAgentManaged { Text("Kept running by a launch agent on this Mac.").font(.callout).foregroundStyle(Color.tweakDetail) }
                    }
                }
                .toggleStyle(SettingsSwitch())
                .disabled(m.launchAgentManaged)
            }
            TweakSection { PermissionsPanel() }
            TweakSection {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                LabeledContent("Source") { Link("github.com/uonknomew/mac-tweaks", destination: repoURL) }
                LabeledContent("Log") {
                    HStack {
                        Button("Copy Diagnostics") { copyDiagnostics() }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([logURL]) }
                    }
                }
            }

        case .clips:
            TweakSection {
                TweakRow(title: "Clipboard history",
                         detail: "⌥⌘C raises a column of everything you copied, newest first. Click pastes, ⇧ or ⌘-click picks several, and sweeping with ⇧ held takes a run. Copies are stored unencrypted on this Mac (Application Support/Clips); ones an app marks as secret are skipped.",
                         on: m.bind({ Clips.shared.enabled }, { Clips.shared.enabled = $0 })) {
                    Picker("Keep history", selection: Binding(get: { Clips.shared.history?.keepDays ?? 30 }, set: { v in m.write { Clips.shared.history?.keepDays = v }; m.objectWillChange.send() })) {
                        ForEach([("1 day", 1), ("1 week", 7), ("1 month", 30), ("3 months", 90), ("1 year", 365), ("Forever", 0)], id: \.1) { Text($0.0).tag($0.1) }
                    }
                    Button("Clear History (keeps pinned)") { m.write { Clips.shared.history?.clear() } }
                }
            }
            TweakSection {
                TweakRow(title: "Paste animation",
                         detail: "The entries you paste fly to where you are typing while the others fold away.",
                         on: m.bind({ ClipFly.enabled }, { ClipFly.enabled = $0 })) {
                    Picker("Animation", selection: Binding(get: { ClipFly.style }, set: { v in m.write { ClipFly.style = v }; m.objectWillChange.send() })) {
                        ForEach(ClipFly.styles, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Picker("Curve", selection: Binding(get: { ClipFly.curve }, set: { v in m.write { ClipFly.curve = v }; m.objectWillChange.send() })) {
                        ForEach(ClipFly.curves, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Button("Preview to the Pointer") { Clips.shared.previewFlight() }
                }
            }

        case .menubar:
            MenuBarSettings(m: m)

        case .windows:
            TweakSection {
                if !CGPreflightScreenCaptureAccess() {
                    LabeledContent("Smooth window glides and switcher previews need Screen Recording") {
                        Button("Allow…") {
                            if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
                        }
                    }
                }
                TweakRow(title: "Close and quit what you point at",
                         detail: "Point and press ⌘W or ⌘Q (or middle-click, ⌘-middle-click). In Mission Control and the app switcher ⌘W hides the app; on a Dock icon it closes its windows. ⌘Q quits. Middle clicks inside apps are left alone.",
                         on: m.key("hoverQuit"))
                TweakRow(title: "Keep the search panel centred",
                         detail: "Apple's compact search panel (⌘Space) opens in the middle of the display your pointer is on, and goes back there after being dragged.",
                         needs: "Needs macOS 27",
                         on: m.key("searchCenter"))
                TweakRow(title: "Animate window snapping",
                         detail: "The window shortcuts you set in Rectangle Pro glide the window into place instead of jumping. Maximize twice to restore.",
                         needs: "Works with Rectangle Pro", status: a.windowMotion.status,
                         on: m.bind({ a.windowMotion.enabled }, { a.windowMotion.enabled = $0 }))
                TweakRow(title: "Merge All Windows in Safari", detail: "Show a button in free toolbar space when Safari can combine its windows into tabs.", on: m.key("safariMerge"))
                TweakRow(title: "Tab overview shortcuts",
                         detail: "In Safari and Finder tab overview: ⌘W or a middle click closes the tab you point at, ⇧-click picks several, ⇧⌘Z brings back ones closed in Safari. Finder gets ⇧⌘\\ for its overview too.",
                         on: m.key("nativeTabs"))
                TweakRow(title: "Screenshot toolbar where you let go",
                         detail: "After you drag an area with ⇧⌘5, its options bar moves to where you let go of the drag instead of the bottom of the screen.",
                         on: m.key("screenshotPlacement"))
            }

        case .dock:
            TweakSection {
                TweakRow(title: "Dock side per display",
                         detail: "The Dock moves to the side you pick for the display your pointer is on. External displays need the Dock set to hide, and a second display.",
                         needs: a.dockEdges.available ? nil : "Not available on this version of macOS",
                         on: m.bind({ a.dockEdges.tracking }, { a.dockEdges.setTracking($0) })) {
                    ForEach(a.dockEdges.displays) { d in
                        if d.isBuiltIn {
                            LabeledContent(d.name, value: "Bottom")
                        } else {
                            Picker(d.name, selection: Binding(get: { d.edge }, set: { e in guard e != d.edge else { return }; m.write { a.dockEdges.set(e, for: d.id) }; m.objectWillChange.send() })) {
                                ForEach(DockEdge.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                        }
                    }
                }
                TweakRow(title: "Fix a hidden Dock that leaves a gap",
                         detail: "When the Dock is set to hide but windows still stop short of its edge (a macOS bug), the Dock is restarted to give the space back.",
                         on: m.key("dockWatch"))
            }

        case .switcher:
            TweakSection {
                TweakRow(title: "Cursor-following app switcher",
                         detail: "⌘Tab opens a Liquid Glass switcher on the display your pointer is on, and a clicked app comes to that display; letting go of ⌘ or pressing ↩ takes the pointer to the app instead. Hover a tile and press Q to quit it, H or W to hide it.",
                         on: m.bind({ a.appSwitcher.enabled }, { a.appSwitcher.enabled = $0 }))
                TweakRow(title: "Show windows for the selected app",
                         detail: "When an app has several windows, choose one above its icon. Screen Recording adds thumbnails.",
                         on: m.bind({ UserDefaults.standard.bool(forKey:"CursorAppSwitcherWindowPickerEnabled") },
                                    { UserDefaults.standard.set($0,forKey:"CursorAppSwitcherWindowPickerEnabled") }))
                TweakRow(title: "Apple's ⌘Tab brings the window along",
                         detail: "With the switcher above off, the app you pick in the normal ⌘Tab still moves to the display your pointer is on.",
                         on: m.key("nativeSwitchFollows"))
            }

        case .launcher:
            TweakSection {
                TweakRow(title: "Glass shine on Raycast",
                         detail: "Draws a bright glass rim and sheen over Raycast's window. Raycast's rows and selection stay as they are.",
                         needs: "Needs Raycast",
                         on: m.bind({ RaycastShine.shared.enabled }, { RaycastShine.shared.enabled = $0 }))
                TweakRow(title: "Glass Launcher",
                         detail: "A Liquid Glass command bar for apps, files, emoji, sums, units, currency, weather and world time. Type to search, ↩ to open, ⌘K for actions.",
                         on: m.bind({ a.launcher.enabled }, { a.launcher.enabled = $0 })) {
                    LabeledContent("Shortcut") {
                        Picker("", selection: Binding(get: { "\(a.launcher.hotKeyCode)-\(a.launcher.hotKeyMods)" }, set: { v in
                            let parts = v.split(separator: "-").compactMap { Int($0) }
                            guard parts.count == 2, v != "\(a.launcher.hotKeyCode)-\(a.launcher.hotKeyMods)", !snapshotting else { return }
                            a.launcher.enabled = false
                            UserDefaults.standard.set(parts[0], forKey: "glassLauncherKey")
                            UserDefaults.standard.set(parts[1], forKey: "glassLauncherMods")
                            a.launcher.enabled = true
                            a.syncMenu(); m.objectWillChange.send()
                        })) {
                            Text("⌥ Space").tag("\(kVK_Space)-\(optionKey)")
                            Text("⌘ Space").tag("\(kVK_Space)-\(cmdKey)")
                            Text("⌃ Space").tag("\(kVK_Space)-\(controlKey)")
                            Text("⌥⌘ Space").tag("\(kVK_Space)-\(optionKey | cmdKey)")
                        }
                        .labelsHidden().fixedSize()
                    }
                    if a.launcher.hotKeyMods == UInt32(cmdKey) {
                        Text("⌘Space belongs to Spotlight until you turn that off in Keyboard Shortcuts.").font(.caption).foregroundStyle(Color.tweakDetail)
                    }
                }
                TweakRow(title: "Emoji & Symbols shortcut",
                         detail: "Press ⌥⌘E to open the emoji picker from any app.",
                         on: m.bind({ a.launcher.emojiShortcutEnabled }, { a.launcher.emojiShortcutEnabled = $0 }))
                TweakRow(title: "Web answers and suggestions",
                         detail: "Sends what you type in the launcher to Google (suggestions), Wikipedia, Open-Meteo (weather and places) and frankfurter.dev (currency). Off: nothing is sent while you type.",
                         on: m.key("launcherWeb"))
            }

        case .mouse:
            #if PERSONAL
            TweakSection("Trackpad") { PalmSettings(); TripleClickSetting() }
            #endif
            #if PERSONAL
            if FileManager.default.isExecutableFile(atPath: mouseHelper.path) {
                TweakSection {
                    LabeledContent("Yenkee mouse") { Button("Configure…") { m.write { _ = try? Process.run(mouseHelper, arguments: []) } } }
                }
            }
            #endif
            TweakSection {
                TweakRow(title: "Play/pause follows the pointer",
                         detail: "The play/pause key controls the window under the pointer: Spotify, Music, a video player or a YouTube tab, not whatever played last.",
                         on: m.key("mediaKeys"))
                TweakRow(title: "Mouse side buttons",
                         detail: "Tap back for Back. Hold back and move up or down to zoom, left or right to rotate. Hold forward and move for gestures. Press both together for the ring.",
                         needs: "For mice whose side buttons are set to type ⌘[ and ⌘]",
                         on: m.key("sideButtons"))
                TweakRow(title: "Glass Ring",
                         detail: "Logi's Actions Ring redrawn in Liquid Glass, with the same actions and folders. Folders fan out when you rest on them; click to run.",
                         needs: "Needs Logi Options+. Opens when you press both mouse side buttons, so keep Mouse side buttons on",
                         on: m.bind({ GlassRing.shared.enabled }, { GlassRing.shared.enabled = $0 }))
            }
            TweakSection("Keys") {
                TweakRow(title: "Built-in keyboard shortcuts",
                         detail: "The dictation key (F5) switches the microphone, ⌥F5 the sound output, and the moon key turns the built-in trackpad off. Off: the keys do what macOS normally does.",
                         on: m.key("keyboardTweaks") { a.microphone.setKeys($0) })
                LabeledContent("Switch microphone") { HStack { KeyCaps(label: "F5"); Text("tap to cycle, hold to pick").foregroundStyle(Color.tweakDetail) } }
                LabeledContent("Switch sound output") { HStack { KeyCaps(label: "⌥F5") } }
                LabeledContent("Built-in trackpad") {
                    HStack {
                        KeyCaps(label: "F18")
                        Button(a.microphone.trackpadOff ? "Turn On" : "Turn Off") { m.write { a.microphone.flipTrackpad() }; m.objectWillChange.send() }
                            .disabled(!a.microphone.keysOn)
                    }
                }
                TweakRow(title: "Always keep a pointer",
                         detail: "The trackpad only goes off while another mouse is connected, and comes back if it is unplugged. Off: it does what you last chose.",
                         on: m.key("trackpadNeedsMouse"))
            }

        case .sound:
            TweakSection {
                Picker("Microphone", selection: Binding(get: { _ = m.tick; return current() }, set: { id in
                    if id != current(), !snapshotting, let mic = inputs().first(where: { $0.id == id }) { a.microphone.switchTo(mic) }
                })) {
                    ForEach(inputs(), id: \.id) { Text(displayName($0.name)).tag($0.id) }
                }
            }
            TweakSection {
                TweakRow(title: "AirPods stay headphones",
                         detail: "Bluetooth headphones are never used as the microphone, so they keep high-quality stereo sound instead of dropping to call quality.",
                         on: m.bind({ a.airPodsGuard.enabled }, { a.airPodsGuard.enabled = $0 }))
                TweakRow(title: "Playback Mirror",
                         detail: "Keep Spotify and Music in sync. Switch apps to hear the matching song once it is ready. Music needs the song in your library. Spotify following Music needs a Spotify extension that is not included.",
                         status: a.mirror.status,
                         on: m.bind({ a.mirror.enabled }, { a.mirror.enabled = $0 }))
                TweakRow(title: "iPhone audio plays on this Mac",
                         detail: "Only while AirPods are connected to the Mac as its sound output: with the iPhone on a cable, you hear it through them too. The iPhone shows a purple screen-share pill while it plays. Needs iOS 27 and pymobiledevice3.",
                         status: a.iPhoneAudio.status,
                         on: m.bind({ a.iPhoneAudio.enabled }, { a.iPhoneAudio.enabled = $0 }))
            }

        case .files:
            TweakSection {
                TweakRow(title: "Keep Awake",
                         detail: "Stops the Mac sleeping while a render or download runs. Switches itself off after the time you pick, and never stays on after a restart.",
                         status: KeepAwake.shared.status,
                         on: m.bind({ KeepAwake.shared.enabled }, { KeepAwake.shared.enabled = $0 })) {
                    Picker("For", selection: Binding(get: { KeepAwake.shared.minutes }, set: { v in m.write { KeepAwake.shared.minutes = v; if KeepAwake.shared.enabled { KeepAwake.shared.enabled = false; KeepAwake.shared.enabled = true } }; m.objectWillChange.send() })) {
                        ForEach(KeepAwake.choices, id: \.1) { Text($0.0).tag($0.1) }
                    }
                    .onAppear { KeepAwake.shared.onChange = { m.objectWillChange.send() } }
                }
                TweakRow(title: "Low disk space card",
                         detail: "Under 40 GB free, a card appears at the top right with a Clean up button that empties the Trash and clears app caches. Click the card to look at the Trash first; × keeps it quiet for a day. Finder empties the Trash, so macOS asks once to let Mac Tweaks control Finder.",
                         on: m.bind({ LowSpace.shared.enabled }, { LowSpace.shared.enabled = $0 }))
                TweakRow(title: "Move Finder files into ChatGPT", detail: "Cut with ⌘X, then paste with ⌘V. After the attachment appears, the original moves to Trash. A copy stays in Mac Tweaks’ Chat Attachments folder.", on: m.key("chatFileMove"))
                TweakRow(title: "Copy Downloads to iCloud Drive",
                         detail: "Everything in Downloads is mirrored one way to iCloud Drive/Downloads, so you can reach it from your phone. Nothing is copied back. A different file of the same name already there goes to Trash first.",
                         status: a.downloadsSync.lastSummary,
                         on: m.bind({ a.downloadsSync.enabled }, { a.downloadsSync.enabled = $0 }))
                TweakRow(title: "Clean up after uninstalled apps",
                         detail: "When an app leaves Applications, its leftover support files and caches go to the Trash. Updates and Apple's own apps are skipped. Sandbox containers need Full Disk Access.",
                         status: a.janitor.status,
                         on: m.bind({ a.janitor.enabled }, { a.janitor.enabled = $0 }))
                TweakRow(title: "No Game Mode rocket",
                         detail: "Removes the Game Mode rocket that macOS puts in the menu bar when it thinks a game is open. Game Mode stays off as a result.",
                         on: m.bind({ a.noRocket.enabled }, { a.noRocket.enabled = $0 }))
            }

        case .extras:
            TweakSection {
                TweakRow(title: "Discord shows what you work in",
                         detail: "While After Effects, Photoshop, Claude or Codex is open, Discord shows it as your activity, like a game. File names are never shown.",
                         needs: "Each app needs an application ID from discord.com/developers",
                         status: a.discord.status,
                         on: m.bind({ a.discord.enabled }, { a.discord.enabled = $0 })) {
                    ForEach(a.discord.apps, id: \.key) { app in
                        TextField(app.label, text: Binding(get: { m.discordIDs[app.key] ?? "" }, set: { m.setDiscordID(app.key, $0) }),
                                  prompt: Text("Application ID"))
                    }
                }
                TweakRow(title: "AltServer: sign in with Touch ID",
                         detail: "When AltServer asks for your Apple Account, Touch ID fills it in from your keychain.",
                         status: a.altSignIn.hasSaved ? a.altSignIn.status : "Asks for your Apple Account once, then remembers it",
                         on: m.bind({ a.altSignIn.enabled }, { a.altSignIn.enabled = $0 })) {
                    if a.altSignIn.hasSaved { Button("Forget Saved Account") { m.write { a.altSignIn.forget() }; m.objectWillChange.send() } }
                }
                TweakRow(title: "Spotify bridge",
                         detail: "Serves trackpad swipe phases, the beat of the playing song, the sung part for lyric cards and the Dock's position on 127.0.0.1:47821, for Spicetify extensions.",
                         needs: "Takes effect after a relaunch",
                         on: m.key("spotifyBridge")) {
                    CardLinksField()
                }
            }
        }
    }
}

/// Lyric cards as web pages: off while the field is empty.
struct CardLinksField: View {
    @AppStorage("cardLinksRepo") private var repo = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Lyric card links", text: $repo, prompt: Text("your-name/cards"))
            Text(problem ?? "A public GitHub Pages repo of yours. Lyric cards you send to your iPhone or copy as a link go online there, with their sound, for anyone who has the link. Empty: the video goes over AirDrop.")
                .font(.caption).foregroundStyle(problem == nil ? Color.tweakDetail : .orange).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var problem: String? {
        guard !repo.isEmpty else { return nil }
        guard CardShare.valid(repo) else { return "Write it as your-name/repo." }
        return CardShare.gh == nil ? "This needs the GitHub command line tool (gh), signed in to your account." : nil
    }
}

// MARK: window

final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: SettingsModel
    init(app: App) { model = SettingsModel(app: app) }

    func show(page: SettingsPage = .general) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Mac Tweaks"
            w.isOpaque = false
            w.backgroundColor = .clear
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.toolbarStyle = .unified
            w.contentViewController = NSHostingController(rootView: SettingsView(m: model, page: page))
            w.setContentSize(NSSize(width: 760, height: 620))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setFrameAutosaveName("MacTweaksSettings")
            if !w.setFrameUsingName("MacTweaksSettings") { w.center() }
            window = w
        }
        model.startRefreshing()
        // A menu-bar app shows in the Dock only while its window is open, so ⌘Tab can find it.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.stopRefreshing()
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: development snapshot
// `--snapshot <folder> [dark]` from a build outside /Applications: draws every page in a window placed off every
// screen, saves PNGs and quits. Starts no tweaks, takes no focus.
/// Draws controls as they look in the front app, without becoming the front app.
final class SnapshotApplication: NSApplication {
    override var isActive: Bool { true }
}

final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

var snapshotKeep: [AnyObject] = []
func settingsSnapshot(_ dir: String, dark: Bool) {
    let app = App()
    snapshotKeep.append(app)
    let model = SettingsModel(app: app)
    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    var pages = SettingsPage.allCases[...]
    func next() {
        guard let p = pages.popFirst() else { exit(0) }
        let w = OffscreenWindow(contentRect: NSRect(x: -6000, y: 200, width: 760, height: 620),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Mac Tweaks"; w.toolbarStyle = .unified
        w.isOpaque = false; w.backgroundColor = .clear
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
        w.contentViewController = NSHostingController(rootView: SettingsView(m: model, page: p).environment(\.controlActiveState, .key).tint(.blue))
        w.setContentSize(NSSize(width: 760, height: 620))
        w.setFrameOrigin(NSPoint(x: -6000, y: 200))
        w.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            typealias Cap = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            if let h = dlopen(nil, RTLD_NOW), let f = dlsym(h, "CGWindowListCreateImage"),
               let img = unsafeBitCast(f, to: Cap.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue() {
                let rep = NSBitmapImageRep(cgImage: img)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(p.rawValue).png"))
            }
            w.orderOut(nil)
            next()
        }
    }
    next()
}

struct MenuBarSettings: View {
    @ObservedObject var m: SettingsModel
    private var h: MenuBarHider { MenuBarHider.shared }
    var body: some View {
        let _ = m.tick
        let valance = FileManager.default.fileExists(atPath: "/Applications/Valance.app")
        TweakSection {
                    Toggle("Hide input and Music Recognition when idle", isOn:m.bind({ h.idle.enabled }, { h.idle.enabled = $0 }))
                    if h.idle.enabled {
                        Stepper("After \(Int(h.idle.minutes)) min",value:Binding(get:{ h.idle.minutes },set:{ v in m.write { h.idle.minutes = v }; m.objectWillChange.send() }), in:1...60)
                        Text("The built-in chevron hides too. Move to the right of the menu bar or switch language to reveal.").font(.callout)
                    }
            if valance && !h.running {
                LabeledContent("Valance is still doing this job") { Button("Move It Here…") { m.write { h.takeOver() } } }
                Text("Asks once for the Control Center settings folder, then retires the standalone login item. Your lists come along.")
                    .font(.callout).foregroundStyle(Color.tweakDetail)
            } else {
                TweakRow(title: "Hide menu-bar icons",
                         detail: "Click the chevron to show them, ⌥-click to show everything, right-click for the Mac Tweaks menu. The first time asks for one folder and may restart Mac Tweaks.",
                         on: m.bind({ h.enabled }, { on in
                             if on { RunLoop.main.perform { h.turnOn(); m.objectWillChange.send() } }
                             else { Feature.set("menuBarHider", false); h.stop() }
                         })) {
                    if !h.running {
                        LabeledContent("Needs the Control Center settings folder") { Button("Allow Access…") { m.write { h.turnOn() } } }
                    }
                    LabeledContent("Hide again after") {
                        Slider(value: Binding(get: { h.rehide }, set: { v in m.write { h.rehide = v }; m.objectWillChange.send() }), in: 1...10, step: 0.5).frame(width: 160)
                        Text(String(format: "%.1f s", h.rehide)).monospacedDigit()
                    }
                }
            }
        }
        if h.running {
            TweakSection("Icons") {
                ForEach(h.menuApps()) { a in
                    LabeledContent {
                        ModePicker(mode: h.buried.contains(a.id) ? 2 : h.hidden.contains(a.id) ? 1 : 0) { mode in
                            m.write {
                                var hid = h.hidden, bur = h.buried
                                hid.remove(a.id); bur.remove(a.id)
                                if mode == 1 { hid.insert(a.id) } else if mode == 2 { bur.insert(a.id) }
                                h.hidden = hid; h.buried = bur
                            }
                            m.objectWillChange.send()
                        }
                    } label: {
                        HStack(spacing: 8) { if let i = a.icon { Image(nsImage: i).resizable().frame(width: 20, height: 20) }; Text(a.name) }
                    }
                }
            }
        }
    }
}
