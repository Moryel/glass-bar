import AppKit
import SwiftUI

// Keycaps: the bar as a row of the Mac's own keys. Every button is a black key over a lit base: the backlight seeps out
// around it, a held key goes down, a key that's on lights a small LED like Caps Lock. In this style the glass color is the
// color of the keys, glow the backlight, edge the screen's light on their top edge, shadow how tall they stand.

/// The colors of one key.
struct KeyLook {
    var top: Color
    var bottom: Color
    /// the cap's front edge, seen under its top
    var wall: Color
    /// what seeps out around the key: the backlight, or a colored key's own color
    var light: Color
    var legend: Color
    var led: Color?
    /// legends glow on dark keys only
    var isDark: Bool
}

extension Theme {
    /// the green of the Caps Lock light
    static let ledGreen = Color(hex: 0x32D74B)

    func key(_ role: Role?) -> KeyLook {
        var base = NSColor(glassTint).usingColorSpace(.sRGB) ?? .darkGray
        var light = Color.white, led: Color? = nil, colored = false
        switch role {
        case .active?:
            led = roles["active"].flatMap { Color(hexString: $0.fill ?? "") }.map(Theme.opaque) ?? Theme.ledGreen
            base = base.blended(withFraction: 0.05, of: .white) ?? base
        case .custom(let c)?:
            led = Theme.opaque(c)
        case let r?:
            if let c = keyColor(r) {
                base = NSColor(c).usingColorSpace(.sRGB) ?? base
                light = c
                colored = true
            }
        case nil: break
        }
        func mix(_ f: CGFloat, _ c: NSColor) -> Color { Color(nsColor: base.blended(withFraction: f, of: c) ?? base) }
        let face = Color(nsColor: base), dark = Color(hex: 0x1D1D1F)
        // colored keys keep white legends, as on Apple's own orange and blue buttons
        var legend = colored ? Color.white : text
        if !colored && Color.contrast(legend, face) < 2 { legend = Color.contrast(.white, face) > Color.contrast(dark, face) ? .white : dark }
        return KeyLook(top: mix(0.07, .white), bottom: mix(0.14, .black), wall: mix(0.62, .black), light: light, legend: legend,
                       led: led, isDark: Color.contrast(face, .black) < 4)
    }

    /// keys in a color of their own: the main action, Calculator's operators, warnings
    private func keyColor(_ r: Role) -> Color? {
        if let k = r.key, let c = Color(hexString: roles[k]?.fill ?? "") { return Theme.opaque(c) }
        switch r {
        case .primary: return Color(hex: 0x0A84FF)
        case .accent: return accentColor
        case .operatorKey, .warning: return Color(hex: 0xFF9F0A)
        case .danger: return Color(hex: 0xFF453A)
        case .success: return Color(hex: 0x30D158)
        default: return nil
        }
    }

    private static func opaque(_ c: Color) -> Color { Color(nsColor: NSColor(c).withAlphaComponent(1)) }

    /// The legend of a key; on a dark key it glows a little, lit from below.
    func keyLegend(_ role: Role?) -> AnyShapeStyle {
        let k = key(role)
        guard k.isDark, glow > 0 else { return AnyShapeStyle(k.legend) }
        return AnyShapeStyle(k.legend.shadow(.drop(color: k.legend.opacity(0.38 * glow), radius: 1.3)))
    }

    /// How far a key has gone down and how much of its front edge still shows.
    func keyDepth(_ isHeld: Bool) -> (travel: CGFloat, wall: CGFloat) {
        let s = CGFloat(min(2, max(0, shadow)))
        return isHeld ? (1.2 * s, 0.6 * s) : (0, 2 * s)
    }
}

/// A button's background in the Keycaps style.
struct KeycapBackground: View {
    var role: Role? = nil
    @ObservedObject var b: PressState
    @Environment(\.theme) private var theme
    @Environment(\.isFluid) private var isFluid

    var body: some View {
        let t = theme, k = t.key(role), held = b.isPressed
        let (travel, wall) = t.keyDepth(held)
        let lit = max(b.glow, held ? 0.7 : 0)
        GeometryReader { g in
            let shape = t.shape(g.size.height)
            ZStack {
                // the backlight seeping out around the key, more of it while held
                shape.fill(k.light).blur(radius: 2.5).opacity((0.2 + 0.4 * lit) * t.glow)
                shape.fill(k.wall)
                ZStack {
                    shape.fill(LinearGradient(colors: [k.top, k.bottom], startPoint: .top, endPoint: .bottom))
                    // the screen's light on the matte top and on the edge facing it
                    shape.fill(EllipticalGradient(colors: [.white.opacity((held ? 0.03 : 0.07) * t.glass), .clear], center: .top,
                                                  startRadiusFraction: 0, endRadiusFraction: 0.75))
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity((held ? 0.1 : 0.26) * t.edge), .white.opacity(0.04 * t.edge), .clear],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 0.6)
                }
                .padding(.top, travel)
                .padding(.bottom, wall)
                // on, like Caps Lock
                Circle()
                    .fill(k.led ?? .clear)
                    .frame(width: 3.4, height: 3.4)
                    .shadow(color: k.led ?? .clear, radius: 2)
                    .shadow(color: (k.led ?? .clear).opacity(0.6), radius: 4)
                    .scaleEffect(k.led == nil ? 0.3 : 1)
                    .opacity(k.led == nil ? 0 : 1)
                    .position(x: min(6.5, g.size.width / 2), y: 6 + travel)
            }
            .animation(isFluid ? .easeOut(duration: 0.35) : nil, value: k.led == nil)
        }
    }
}

/// Keycaps slider: a slot in the bar, lit from below as far as the value; the knob is a small key.
struct KeySlot: View {
    let value: CGFloat
    let isThin: Bool
    let width: CGFloat
    @ObservedObject var b: PressState
    @Environment(\.theme) private var theme

    var body: some View {
        let knob = isThin ? CGSize(width: 12, height: 12) : CGSize(width: 28, height: 20)
        let slot: CGFloat = isThin ? 3 : 5
        let fill = theme.sliderFill ?? Color(hex: 0xF2F4FF)
        ZStack(alignment: .leading) {
            Capsule().fill(.black.opacity(0.75)).frame(height: slot)
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [.black.opacity(0.8), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom),
                                                lineWidth: 0.5))
            Capsule().fill(fill).frame(width: max(slot, width * value), height: slot)
                .shadow(color: fill.opacity(0.6 * theme.glow), radius: 3)
            KeycapBackground(b: b)
                .frame(width: knob.width, height: knob.height)
                .offset(x: min(max(0, width * value - knob.width / 2), width - knob.width))
                .animation(b.isPressed ? Springs.press(theme) : Springs.release(theme), value: b.isPressed)
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: motion

/// Keycaps: where a key is as it comes up out of the bar or goes down into it; `rest` is 0 in place, 1 gone.
struct KeyTravel {
    var y: CGFloat
    var scale: CGFloat
    var brightness: Double
    var opacity: Double

    init(_ rest: CGFloat, arriving: Bool) {
        let q = 1 - rest
        // coming up it overshoots a little, the way a key springs back
        y = 11 * rest * rest - (arriving ? 4 * sin(.pi * q) * q * q * q : 0)
        scale = 1 - 0.06 * rest
        // and catches the backlight just before it lands
        let flash = arriving ? 2.7 * pow(q, 4) * (1 - q) : 0
        brightness = Double(flash - 0.45 * rest)
        opacity = Double(min(1, 3 * q))
    }
}

extension PressOrigin {
    /// keycaps ripple out of the last key let go of; a little longer than `recent`, since a ripple outlasts it
    static var lastX: CGFloat? { Date().timeIntervalSince(at) < 1.5 * Springs.slow ? frame?.midX : nil }
}

/// Keycaps: one set of keys giving way to another. The old keys go down into the bar and the new ones come up behind them,
/// rippling out of the key just pressed (or from the left). What isn't a key (labels, the track bar) shows as the ripple passes.
struct KeyWave: ViewModifier, Animatable {
    var p: CGFloat
    let isInsertion: Bool
    /// from left to right across the view itself instead of out of the last press (one app's controls to the next)
    var sweeps = false
    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    func body(content: Content) -> some View {
        let t = isInsertion ? p : 1 - p
        // the old keys lead, the new ones follow close behind
        let s = isInsertion ? max(0, (t - 0.2) / 0.8) : min(1, t / 0.8)
        let origin = sweeps ? nil : PressOrigin.lastX
        content
            .transformEnvironment(\.flow) {
                $0 = Flow.swapping(Flow(t: s, isArriving: isInsertion, space: sweeps ? "flow" : "bar", origin: origin),
                                   t: t, isInsertion: isInsertion, outer: $0)
            }
            .coordinateSpace(name: "flow")
            .mask { KeyWaveMask(s: s, isInsertion: isInsertion, origin: origin) }
    }
}

/// How far the ripple has come: new keys show inside it, old ones disappear once they're down.
private struct KeyWaveMask: View {
    let s: CGFloat
    let isInsertion: Bool
    let origin: CGFloat?

    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width), me = g.frame(in: .named("bar")), bar = g.bounds(of: .named("bar"))?.width ?? w
            // distances as Flow measures them: from the press across the bar, or from the left edge across the view
            let (o, reach) = origin.map { ($0 - me.minX, max($0, bar - $0, 1)) } ?? (0, w)
            LinearGradient(stops: stops(o, reach, w), startPoint: .leading, endPoint: .trailing)
        }
    }

    private func stops(_ o: CGFloat, _ reach: CGFloat, _ w: CGFloat) -> [Gradient.Stop] {
        let soft: CGFloat = 24
        // new keys start coming up where the ripple's front is; old ones are all the way down a wave's width behind it
        let r = isInsertion ? 2 * s * reach : (2 * s - 1) * reach
        let inside = Color.black.opacity(isInsertion ? 1 : 0), outside = Color.black.opacity(isInsertion ? 0 : 1)
        guard isInsertion || r > 0 else { return [.init(color: .black, location: 0), .init(color: .black, location: 1)] }
        return [.init(color: outside, location: (o - r - soft) / w), .init(color: inside, location: (o - r) / w),
                .init(color: inside, location: (o + r) / w), .init(color: outside, location: (o + r + soft) / w)]
    }
}

/// Keycaps: a key coming up out of the bar, or going back down (an app opening or quitting in the Dock).
private struct KeyDepth: ViewModifier {
    let rest: CGFloat
    func body(content: Content) -> some View {
        let k = KeyTravel(rest, arriving: false)
        content.offset(y: k.y).scaleEffect(k.scale, anchor: .bottom).brightness(k.brightness).opacity(k.opacity)
    }
}

extension AnyTransition {
    /// keycaps: one bar's keys go down and the next one's come up, rippling out of the key just pressed
    static var keySwap: AnyTransition { keyWave(sweeps: false) }
    /// keycaps: the same as a wave from left to right
    static var keySweep: AnyTransition { keyWave(sweeps: true) }
    static var keyPop: AnyTransition { .modifier(active: KeyDepth(rest: 1), identity: KeyDepth(rest: 0)) }

    private static func keyWave(sweeps: Bool) -> AnyTransition {
        .asymmetric(insertion: .modifier(active: KeyWave(p: 0, isInsertion: true, sweeps: sweeps), identity: KeyWave(p: 1, isInsertion: true, sweeps: sweeps)),
                    removal: .modifier(active: KeyWave(p: 0, isInsertion: false, sweeps: sweeps), identity: KeyWave(p: 1, isInsertion: false, sweeps: sweeps)))
    }
}

extension AppState {
    /// how one bar gives way to the next
    var barChange: AnyTransition { !isFluid ? .focusIn : theme.isKeys ? .keySwap : .fluidOut }
    /// one app's controls giving way to the next (fluid themes)
    var appChange: AnyTransition { theme.isKeys ? .keySweep : .liquidSwap }
}
