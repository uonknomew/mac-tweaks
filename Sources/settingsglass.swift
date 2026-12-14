import SwiftUI
import AppKit

struct PaneBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.material = .underWindowBackground
        v.alphaValue = 1
        v.state = .active
        return v
    }
    func updateNSView(_ v:NSVisualEffectView,context:Context) {}
}

extension Color {
    static let tweakDetail = Color(nsColor: NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            ? NSColor(srgbRed:0.85,green:0.90,blue:0.98,alpha:1)
            : NSColor(srgbRed:0.16,green:0.22,blue:0.33,alpha:1)
    })
}

struct SettingsSurface:View {
    let accent:Color
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceTransparency) var solid
    var body:some View {
        let dark = scheme == .dark
        ZStack {
            if !solid { PaneBackdrop() }
            (dark ? Color(red:0.025,green:0.065,blue:0.16) : Color(red:0.91,green:0.95,blue:1))
                .opacity(solid ? 1 : dark ? 0.73 : 0.79)
            RadialGradient(colors:[accent.opacity(dark ? 0.23:0.18),.clear],center:.topTrailing,startRadius:5,endRadius:495)
            RadialGradient(colors:[Color.indigo.opacity(0.18),.clear],center:.bottomLeading,startRadius:0,endRadius:420)
        }
    }
}

struct ShinePane: ViewModifier {
    @Environment(\.accessibilityReduceMotion) var still
    @Environment(\.accessibilityReduceTransparency) var solid
    @Environment(\.colorScheme) var scheme
    @State private var spot = UnitPoint(x:0.18,y:0)
    @State private var hover = false
    var radius:CGFloat = 20
    func body(content: Content) -> some View {
        let edge = RoundedRectangle(cornerRadius:radius,style:.continuous)
        content
            .background {
                if solid { edge.fill(Color(nsColor:.controlBackgroundColor)) }
                else {
                    edge.fill(scheme == .dark ? Color(red:0.15,green:0.21,blue:0.32).opacity(0.74) : Color.white.opacity(0.79))
                        .shadow(color:.black.opacity(scheme == .dark ? 0.16:0.07),radius:7,y:3)
                }
            }
            .overlay {
                ZStack {
                    edge.fill(RadialGradient(colors:[.white.opacity(hover ? 0.085:0.025),.clear],center:spot,startRadius:1,endRadius:215))
                    edge.strokeBorder(LinearGradient(colors:[.white.opacity(0.35),.white.opacity(0.035),.white.opacity(0.14)],startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:0.8)
                    edge.strokeBorder(RadialGradient(colors:[.white.opacity(hover ? 0.65:0.24),.clear],center:spot,startRadius:0,endRadius:140),lineWidth:1)
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
            .background(GeometryReader { proxy in
                Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    guard !still && !solid else { return }
                    switch phase {
                    case .active(let p):
                        hover = true
                        spot = UnitPoint(x:p.x/max(1,proxy.size.width),y:p.y/max(1,proxy.size.height))
                    case .ended:
                        hover = false
                        spot = UnitPoint(x:0.18,y:0)
                    }
                }
            })
            .animation(still ? nil : .easeOut(duration:0.22),value:hover)
    }
}

struct TweakSection<Content:View>:View {
    let title:String
    let content:Content
    init(_ title:String = "", @ViewBuilder content:()->Content) {
        self.title=title
        self.content=content()
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            if !title.isEmpty { Text(title).font(.headline).padding(.leading,8) }
            VStack(alignment:.leading,spacing:0) {
                Group(subviews:content) { rows in
                    ForEach(rows) { item in
                        if item.id != rows.first?.id { Divider().overlay(Color.primary.opacity(0.05)) }
                        item.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,12)
                    }
                }
            }
            .padding(.horizontal,18).padding(.vertical,5)
            .modifier(ShinePane())
        }
    }
}

#if PERSONAL
struct ZoneLegend:LabelStyle {
    let tone:Color
    func makeBody(configuration:Configuration)->some View {
        HStack(spacing:7) { configuration.icon.font(.system(size:9)).foregroundStyle(tone); configuration.title }
    }
}

struct PalmSettings:View {
    @AppStorage("PalmPercent") var percent = 50
    @AppStorage("PalmEnabled") var enabled = true
    @Environment(\.accessibilityReduceMotion) var still
    var body:some View {
        TweakRow(title:"Trackpad palm rejection",detail:"Ignore the left side while typing and in first-person games. A palm on that side also blocks clicks while you aim.",on:Binding(get:{enabled},set:{PalmZone.shared.setEnabled($0)})) {
            HStack(spacing:18) {
                GeometryReader { proxy in
                    let w = proxy.size.width * CGFloat(percent) / 100
                    ZStack(alignment:.leading) {
                        RoundedRectangle(cornerRadius:12).fill(LinearGradient(colors:[.mint,.teal],startPoint:.topLeading,endPoint:.bottomTrailing))
                        Canvas { ctx,size in
                            var lines=Path()
                            for x in stride(from:-size.height,through:size.width,by:7) {
                                lines.move(to:CGPoint(x:x,y:size.height))
                                lines.addLine(to:CGPoint(x:x+size.height,y:0))
                            }
                            ctx.stroke(lines,with:.color(.white.opacity(0.48)),lineWidth:1.2)
                        }.background(LinearGradient(colors:[Color(red:0.98,green:0.31,blue:0.32),Color(red:0.91,green:0.20,blue:0.37)],startPoint:.top,endPoint:.bottom))
                        .frame(width:w).clipped()
                        Rectangle().fill(.white).frame(width:2).offset(x:w-1)
                        if percent > 20 { Image(systemName:"hand.raised.fill").offset(x:w/2-9) }
                        if percent < 80 { Image(systemName:"checkmark").offset(x:(proxy.size.width+w)/2-9) }
                    }.font(.system(size:17,weight:.bold)).foregroundStyle(.white).clipShape(RoundedRectangle(cornerRadius:12))
                    .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(.white.opacity(0.52)))
                    .animation(still ? nil : .smooth(duration:0.13),value:percent)
                }.frame(width:150,height:88).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:5) {
                    Label("\(percent)% blocked",systemImage:"circle.fill").font(.headline).monospacedDigit().labelStyle(ZoneLegend(tone:.red))
                    Slider(value:Binding(get:{Double(percent)},set:{PalmZone.shared.setPercent($0.rounded())}),in:0...95).tint(.blue).accessibilityLabel("Blocked percentage")
                    Label("\(100-percent)% active",systemImage:"circle.fill").font(.callout).monospacedDigit().labelStyle(ZoneLegend(tone:.mint))
                }
            }.padding(.top,8)
        }
    }
}
#endif

struct TripleClickSetting:View {
    @AppStorage("DisableTripleMiddle") var disabled=false
    var body:some View {
        TweakRow(title:"Three-finger middle click",detail:"Press with three fingers to middle-click. Hold ⌘ to quit the app under the pointer.",on:Binding(get:{!disabled},set:{disabled = !$0}))
    }
}

// Keep the enabled state visible even when the window loses key status.
struct SettingsSwitch: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityDifferentiateWithoutColor) private var showMarks
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration:Configuration) -> some View {
        let active = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing:16) {
                configuration.label.frame(maxWidth:.infinity,alignment:.leading)
                ZStack(alignment:active ? .trailing:.leading) {
                    Capsule()
                        .fill(active ? LinearGradient(colors:[Color(red:0.03,green:0.63,blue:1),.blue],startPoint:.topLeading,endPoint:.bottomTrailing)
                            : LinearGradient(colors:[Color.secondary.opacity(0.52),Color.secondary.opacity(0.38)],startPoint:.top,endPoint:.bottom))
                        .overlay(Capsule().strokeBorder(.white.opacity(hovering ? 0.6:0.16)))
                        .shadow(color:active ? .blue.opacity(hovering ? 0.45:0.18):.clear,radius:5,y:1)
                    if showMarks {
                        Image(systemName:active ? "line.vertical":"circle")
                            .font(.system(size:8,weight:.bold)).foregroundStyle(.white)
                            .frame(width:19).frame(maxWidth:.infinity,alignment:active ? .leading:.trailing)
                    }
                    Capsule().fill(.white).frame(width:23,height:16).padding(3)
                        .shadow(color:.black.opacity(0.24),radius:1.5,y:1)
                }
                .frame(width:45,height:22)
                .animation(still ? nil : .snappy(duration:0.2),value:active)
                .scaleEffect(hovering && !still ? 1.04:1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 && enabled }
        .animation(still ? nil : .easeOut(duration:0.13),value:hovering)
        .accessibilityRepresentation {
            Toggle(isOn:configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}
