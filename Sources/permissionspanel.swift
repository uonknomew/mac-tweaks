import SwiftUI
import CoreGraphics
import ApplicationServices

/// What Mac Tweaks is allowed to do, read without ever asking: nothing here shows a system prompt.
enum Grant { case allowed, blocked, closed }

enum Permissions {
    static func accessibility() -> Grant { AXIsProcessTrusted() ? .allowed : .blocked }
    static func screenRecording() -> Grant { CGPreflightScreenCaptureAccess() ? .allowed : .blocked }

    /// Apple events to another app. `closed` when that app isn't running (macOS can't say without launching it).
    static func automation(_ bundleID: String) -> Grant {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return .closed }
        var address = AEAddressDesc()
        let id = Array(bundleID.utf8)
        guard AECreateDesc(DescType(typeApplicationBundleID), id, id.count, &address) == noErr else { return .closed }
        defer { AEDisposeDesc(&address) }
        let status = AEDeterminePermissionToAutomateTarget(&address, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
        return status == noErr ? .allowed : (status == OSStatus(procNotFound) ? .closed : .blocked)
    }

    static func summary() -> String {
        func word(_ g: Grant) -> String { switch g { case .allowed: "allowed"; case .blocked: "NOT allowed"; case .closed: "not checked (app closed)" } }
        return "Accessibility: \(word(accessibility()))\nScreen Recording: \(word(screenRecording()))\nAutomation → Spotify: \(word(automation("com.spotify.client")))\nAutomation → Music: \(word(automation("com.apple.Music")))"
    }
}

struct PermissionsPanel: View {
    @State private var tick = 0
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private struct Item { let title: String, why: String, grant: Grant, pane: String }
    private var items: [Item] {
        _ = tick
        return [
            Item(title: "Accessibility", why: "Hover keys, the ⌘Tab switcher, window snapping", grant: Permissions.accessibility(), pane: "Privacy_Accessibility"),
            Item(title: "Screen Recording", why: "Window pictures in the switcher and snapping", grant: Permissions.screenRecording(), pane: "Privacy_ScreenCapture"),
            Item(title: "Automation: Spotify", why: "Play and pause follow the pointer", grant: Permissions.automation("com.spotify.client"), pane: "Privacy_Automation"),
            Item(title: "Automation: Music", why: "Play and pause follow the pointer", grant: Permissions.automation("com.apple.Music"), pane: "Privacy_Automation"),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Permissions").font(.system(size: 14, weight: .semibold))
            ForEach(items, id: \.title) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.grant == .allowed ? "checkmark.circle.fill" : item.grant == .blocked ? "exclamationmark.triangle.fill" : "moon.zzz.fill")
                        .foregroundStyle(item.grant == .allowed ? Color.green : item.grant == .blocked ? Color.orange : Color.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                        Text(item.grant == .closed ? "\(item.why). Open the app to check." : item.why).font(.callout).foregroundStyle(Color.tweakDetail)
                    }
                    Spacer()
                    if item.grant == .blocked {
                        Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(item.pane)")!) }
                    }
                }
            }
        }
        .onReceive(timer) { _ in tick += 1 }
    }
}

/// Version, permissions and the end of the log, on the clipboard for a bug report. Contains no clipboard history or file names.
func copyDiagnostics() {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    let tail = ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").split(separator: "\n").suffix(100).joined(separator: "\n")
    let size = ((try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size]) as? Int ?? 0) / 1024
    let text = "Mac Tweaks \(version), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\nLog \(size) KB\n\(Permissions.summary())\n\nLast 100 log lines:\n\(tail)\n"
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
