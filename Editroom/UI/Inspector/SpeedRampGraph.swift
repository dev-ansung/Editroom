import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Beside the Speed field: turns the clip's speed ramp on (the graph opens) or off. A small ramp
/// curve, lit like an active fade curve when on.
struct RampButton: View {
    let on: Bool
    var help: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // A keyframe: what changes over the clip (a speed ramp, a zoom). Filled while on.
            Image(systemName: on ? "diamond.fill" : "diamond")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(on ? Theme.accent : Theme.textDim)
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(on ? Theme.accent.opacity(0.16) : Theme.ink.opacity(hovering ? 0.12 : 0.06)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help ?? (on ? "Remove the speed ramp" : "Speed ramp: ease into and out of the speed"))
    }
}

/// A clip's speed across its footage, under the Speed row. The flat middle is the speed (the same as
/// the slider). An inner dot pulled in from either edge makes a ramp; its outer dot then slides left or
/// right to say where the ramp begins, and up or down for the speed before (or after) it. Across the graph
/// is the clip's footage, which stays put while the clip's length changes.
///
/// Two shapes, picked under the graph: 4-point eases into the speed and back out; 2-point eases from one
/// speed to another and holds it to the end (its right dot sets both where the ease ends and that speed).
/// While a dot is held, its speed shows beside it, its timecode takes the clip length's place under the graph,
/// and the playhead goes to its frame.
struct SpeedRampGraph: View {
    struct Shape {
        var mid: Double
        /// Where the ramps begin and end, as fractions across the footage: in-ramp `p1...p2`, out-ramp `p3...p4`.
        var p1 = 0.0, p2 = 0.0, p3 = 1.0, p4 = 1.0
        var start: Double
        var end: Double
        var hasIn: Bool { p2 - p1 > 0.001 }
        var hasOut: Bool { p4 - p3 > 0.001 }
        /// Eases in and holds: the In shape.
        var isTwoPoint: Bool { hasIn && !hasOut }
        var mode: Mode { isTwoPoint ? .rampIn : .inOut }
    }

    let clip: Clip
    let fps: Double
    let onEditing: (Bool) -> Void
    /// The shape mid-drag, and the fraction across the footage of the dot being dragged (nil for the flat middle).
    let onChange: (Shape, Double?) -> Void
    /// A shape set in one go (the 2-point / 4-point buttons).
    let onSet: (Shape) -> Void

    private enum Part { case inStart, inEnd, outStart, outEnd, line, startLine, endLine }
    private enum DragAxis { case horizontal, vertical }
    @State private var dragging: Part?
    @State private var dragAxis: DragAxis?
    @State private var drawn: Shape?
    @State private var fromText = ""
    @State private var fromCancelled = false
    @FocusState private var fromFocused: Bool
    /// The shape the graph was in when the drag began, kept until it ends (a dot pulled away mid-drag
    /// doesn't switch it).
    @State private var draggingMode = Mode.rampIn

    /// In (ease from one speed into another and hold) or In/Out (ease in and back out). There's no Out: easing
    /// from one speed into another at the end is an In with its dots further along.
    enum Mode: String, CaseIterable { case rampIn = "in", inOut }

    private static let lo = 0.1, hi = 10.0
    private static let height: CGFloat = 76

    /// Timeline time of a point `f` of the way across a clip's footage.
    static func time(of f: Double, in clip: Clip) -> Double {
        let s0 = clip.sourceStart
        return clip.start + clip.timelineSpan(from: s0, to: s0 + clip.sourceLength * min(1, max(0, f)))
    }

    /// The clip's ramp as the graph draws it.
    private var shape: Shape {
        let s0 = clip.sourceStart, L = max(1e-6, clip.sourceLength), s1 = s0 + L
        let f = { (s: Double) in min(1, max(0, (s - s0) / L)) }
        var out = Shape(mid: clip.speed, start: clip.speed, end: clip.speed)
        if let r = clip.ramp, clip.isRamped {
            if r.inTo > r.inFrom, r.inTo > s0 + 1e-6 {
                out.p1 = f(r.inFrom)
                out.p2 = f(r.inTo)
                out.start = clip.speed(atSource: s0 + out.p1 * L)
            }
            if r.outTo > r.outFrom, r.outFrom < s1 - 1e-6 {
                out.p3 = max(out.p2, f(r.outFrom))
                out.p4 = max(out.p3, f(r.outTo))
                out.end = clip.speed(atSource: s0 + out.p4 * L)
            }
        }
        return out
    }

    private func mode(_ s: Shape) -> Mode { dragging != nil ? draggingMode : s.mode }

    private func y(_ v: Double, _ h: CGFloat) -> CGFloat {
        let n = (log(min(max(v, Self.lo), Self.hi)) - log(Self.lo)) / (log(Self.hi) - log(Self.lo))
        return 6 + (h - 12) * CGFloat(1 - n)
    }

    private func speed(_ y: CGFloat, _ h: CGFloat) -> Double {
        let n = Double(1 - (y - 6) / (h - 12))
        let v = exp(log(Self.lo) + min(1, max(0, n)) * (log(Self.hi) - log(Self.lo)))
        // A little pull toward 100%.
        return abs(log(v)) < 0.06 ? 1 : v
    }

    /// Where each dot is drawn.
    private func points(_ s: Shape, w: CGFloat, h: CGFloat) -> [(Part, CGPoint)] {
        let midY = y(s.mid, h)
        let x = { (f: Double) in min(max(5, CGFloat(f) * w), w - 5) }
        var out: [(Part, CGPoint)] = []
        // In has no way back out, so no dot to start one.
        out.append((.inEnd, CGPoint(x: x(s.p2), y: midY)))
        if mode(s) != .rampIn { out.append((.outStart, CGPoint(x: x(s.p3), y: midY))) }
        if s.hasIn { out.append((.inStart, CGPoint(x: x(s.p1), y: y(s.start, h)))) }
        if s.hasOut { out.append((.outEnd, CGPoint(x: x(s.p4), y: y(s.end, h)))) }
        return out
    }

    var body: some View {
        let s = drawn ?? shape
        VStack(spacing: 5) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        // 100%, for reference.
                        var base = Path()
                        base.move(to: CGPoint(x: 0, y: y(1, h)))
                        base.addLine(to: CGPoint(x: w, y: y(1, h)))
                        ctx.stroke(base, with: .color(Theme.ink.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        // The speed across the footage.
                        let line = curve(s, w: w, h: h)
                        var area = line
                        area.addLine(to: CGPoint(x: w, y: y(1, h)))
                        area.addLine(to: CGPoint(x: 0, y: y(1, h)))
                        area.closeSubpath()
                        ctx.fill(area, with: .color(Theme.ink.opacity(0.05)))
                        ctx.stroke(line, with: .color(Theme.text), lineWidth: 1.5)
                    }
                    ForEach(points(s, w: w, h: h), id: \.0) { part, p in dot(at: p, held: part == dragging) }
                    if let part = dragging, dragAxis == .vertical {
                        let p = anchor(part, s, w: w, h: h)
                        // The speed beside the dot or line while it's locked vertically.
                        let pct = "\(Int((speedAt(part, s) * 100).rounded()))%"
                        Text(pct)
                            .font(Theme.mono(10.5))
                            .foregroundStyle(Theme.text)
                            .fixedSize()
                            .position(x: min(max(26, p.x), w - 26), y: p.y < 16 ? p.y + 12 : p.y - 11)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if dragging == nil {
                        guard let part = hit(g.startLocation, s: s, w: w, h: h) else { return }
                        draggingMode = s.mode
                        dragging = part
                        dragAxis = (part == .line || part == .startLine || part == .endLine) ? .vertical : nil
                        drawn = s
                        onEditing(true)
                    }
                    guard let part = dragging, var d = drawn else { return }
                    if dragAxis == nil {
                        let dx = abs(g.translation.width), dy = abs(g.translation.height)
                        guard dx >= 4 || dy >= 4 else { return }
                        dragAxis = dx >= dy ? .horizontal : .vertical
                        (dragAxis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
                    }
                    guard let axis = dragAxis else { return }
                    let p = g.location
                    var f = Double(min(max(0, p.x), w) / w)
                    if p.x < 6 { f = 0 }
                    if p.x > w - 6 { f = 1 }
                    switch (part, axis) {
                    case (.inEnd, .horizontal):
                        let had = d.hasIn
                        d.p2 = min(max(f, d.p1), d.p3)
                        if !d.hasIn { d.p1 = d.p2; d.start = d.mid } else if !had { d.p1 = 0; d.start = 1 }
                    case (.outStart, .horizontal):
                        let had = d.hasOut
                        d.p3 = max(min(f, d.p4), d.p2)
                        if !d.hasOut { d.p4 = d.p3; d.end = d.mid } else if !had { d.p4 = 1; d.end = 1 }
                    case (.inStart, .horizontal):
                        // Up to its inner dot, never onto it (pulling the inner dot back out removes a ramp).
                        d.p1 = min(f, d.p2 - 0.01)
                    case (.outEnd, .horizontal):
                        d.p4 = max(f, d.p3 + 0.01)
                    case (.inEnd, .vertical), (.outStart, .vertical), (.line, _):
                        d.mid = speed(p.y, h)
                    case (.inStart, .vertical), (.startLine, _):
                        d.start = speed(p.y, h)
                    case (.outEnd, .vertical), (.endLine, _):
                        d.end = speed(p.y, h)
                    }
                    // A ramp squeezed to nothing is gone.
                    if !d.hasIn { d.p1 = 0; d.p2 = 0; d.start = d.mid }
                    if !d.hasOut { d.p3 = 1; d.p4 = 1; d.end = d.mid }
                    drawn = d
                    onChange(d, axis == .vertical ? nil : fraction(part, d))
                }.onEnded { _ in
                    guard dragging != nil else { return }
                    dragging = nil
                    dragAxis = nil
                    drawn = nil
                    NSCursor.arrow.set()
                    onEditing(false)
                })
                .onContinuousHover { phase in
                    guard dragging == nil else { return }
                    if case .active(let p) = phase {
                        switch hit(p, s: s, w: w, h: h) {
                        case .inEnd, .outStart, .inStart, .outEnd: NSCursor.fourWayArrow.set()
                        case .line, .startLine, .endLine: NSCursor.resizeUpDown.set()
                        case nil: NSCursor.arrow.set()
                        }
                    } else {
                        NSCursor.arrow.set()
                    }
                }
            }
            .frame(height: Self.height)
            HStack(spacing: 4) {
                modes(s)
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    Text("From")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                    TextField("", text: $fromText)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .focused($fromFocused)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.text)
                        .frame(width: 36)
                        .onSubmit { fromFocused = false }
                        .onExitCommand { fromCancelled = true; fromFocused = false }
                        .onChange(of: fromFocused) { _, focused in
                            if focused {
                                fromCancelled = false
                            } else {
                                if !fromCancelled { commitFrom(s) }
                                fromText = "\(Int((shape.start * 100).rounded()))%"
                            }
                        }
                        .onChange(of: s.start) { _, v in
                            if !fromFocused { fromText = "\(Int((v * 100).rounded()))%" }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .inspectorDiscardFocus)) { _ in
                            if fromFocused {
                                fromCancelled = true
                                fromFocused = false
                                fromText = "\(Int((shape.start * 100).rounded()))%"
                            }
                        }
                        .onAppear { fromText = "\(Int((s.start * 100).rounded()))%" }
                }
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
                // How long the clip plays with its ramp. (A held dot's time shows on the playhead, which follows it.)
                Text(RangeReadout.length(clip.duration))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.textDim)
                    .help("How long the clip plays with its ramp")
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
    }

    private func commitFrom(_ s: Shape) {
        let cleaned = fromText.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pct = Double(cleaned), pct.isFinite else { return }
        let next = (pct / 100).clamped(to: Self.lo...Self.hi)
        var d = s
        let mirrored = abs(d.end - d.start) < 1e-4
        d.start = next
        if d.hasOut, mirrored { d.end = next }
        if !d.hasIn { d.p1 = 0; d.p2 = min(0.25, d.p3) }
        onSet(d)
    }

    /// In, In/Out.
    private func modes(_ s: Shape) -> some View {
        ShapeLabels(options: [(Mode.rampIn, "In", "Ease from one speed into another"),
                              (.inOut, "In/Out", "Ease into the speed and back out")],
                    picked: mode(s)) { pick($0, from: s) }
    }

    /// Switches shape, keeping as much of the ramp as fits the other one.
    private func pick(_ m: Mode, from s: Shape) {
        guard m != s.mode else { return }
        // Just the ease in: the one ease there is, or the way out turned round to come in.
        let asIn = { (s: Shape) -> Shape in
            var d = s
            if d.hasIn { d.p3 = 1; d.p4 = 1; d.end = d.mid; return d }
            return Shape(mid: s.end, p1: s.p3, p2: s.p4, p3: 1, p4: 1, start: s.mid, end: s.end)
        }
        var d: Shape
        switch m {
        case .rampIn:
            d = asIn(s)
        case .inOut:
            // Ease back to the starting speed, in the room after the first ease (made if there's little).
            d = asIn(s)
            if d.p2 > 0.6 {
                let k = 0.6 / d.p2
                d.p1 *= k; d.p2 *= k
            }
            let room = 1 - d.p2
            d.p3 = d.p2 + room * 0.4
            d.p4 = d.p2 + room * 0.7
            d.end = d.start
        }
        onSet(d)
    }

    /// Where a part's speed label hangs.
    private func anchor(_ part: Part, _ s: Shape, w: CGFloat, h: CGFloat) -> CGPoint {
        let x = { (f: Double) in min(max(5, CGFloat(f) * w), w - 5) }
        switch part {
        case .inStart: return CGPoint(x: x(s.p1), y: y(s.start, h))
        case .outEnd: return CGPoint(x: x(s.p4), y: y(s.end, h))
        case .inEnd: return CGPoint(x: x(s.p2), y: y(s.mid, h))
        case .outStart: return CGPoint(x: x(s.p3), y: y(s.mid, h))
        case .line: return CGPoint(x: CGFloat(s.p2 + s.p3) / 2 * w, y: y(s.mid, h))
        case .startLine: return CGPoint(x: CGFloat(s.p1) / 2 * w, y: y(s.start, h))
        case .endLine: return CGPoint(x: CGFloat(s.p4 + 1) / 2 * w, y: y(s.end, h))
        }
    }

    /// How far across the footage a dot is.
    private func fraction(_ part: Part, _ s: Shape) -> Double {
        switch part {
        case .inStart: s.p1
        case .inEnd: s.p2
        case .outStart: s.p3
        case .outEnd: s.p4
        case .line: (s.p2 + s.p3) / 2
        case .startLine: s.p1 / 2
        case .endLine: (s.p4 + 1) / 2
        }
    }

    private func speedAt(_ part: Part, _ s: Shape) -> Double {
        switch part {
        case .inStart, .startLine: s.start
        case .outEnd, .endLine: s.end
        case .inEnd, .outStart, .line: s.mid
        }
    }

    /// The speed line: flat at the start speed, eased into the middle speed, held, eased out to the end speed.
    private func curve(_ s: Shape, w: CGFloat, h: CGFloat) -> Path {
        let ease = { (u: Double) in u * u * (3 - 2 * u) }
        let blend = { (a: Double, b: Double, u: Double) in exp(log(a) + (log(b) - log(a)) * ease(min(1, max(0, u)))) }
        let at = { (x: Double) -> Double in
            if s.hasIn, x < s.p2 { return x <= s.p1 ? s.start : blend(s.start, s.mid, (x - s.p1) / (s.p2 - s.p1)) }
            if s.hasOut, x > s.p3 { return x >= s.p4 ? s.end : blend(s.mid, s.end, (x - s.p3) / (s.p4 - s.p3)) }
            return s.mid
        }
        var path = Path()
        let n = 160
        for i in 0...n {
            let x = Double(i) / Double(n)
            let pt = CGPoint(x: CGFloat(x) * w, y: y(at(x), h))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }

    /// The nearest dot within reach (an inner dot when they sit together), else the flat middle.
    private func hit(_ p: CGPoint, s: Shape, w: CGFloat, h: CGFloat) -> Part? {
        var near: (part: Part, d: CGFloat)?
        for (part, at) in points(s, w: w, h: h) {
            let d: CGFloat = hypot(p.x - at.x, p.y - at.y)
            guard d < 10 else { continue }
            let inner = part == Part.inEnd || part == Part.outStart
            if let n = near {
                // Two dots together: the inner one, which makes or shapes the ramp.
                if abs(n.d - d) < 2 { if inner { near = (part, d) } } else if d < n.d { near = (part, d) }
            } else {
                near = (part, d)
            }
        }
        if let near {
            // Inner dots on top of each other: whichever side the drag is toward.
            if mode(s) == .inOut, near.part == Part.inEnd || near.part == Part.outStart {
                let x2 = CGFloat(s.p2) * w, x3 = CGFloat(s.p3) * w
                if abs(x2 - x3) < 10 { return p.x < (x2 + x3) / 2 ? .inEnd : .outStart }
            }
            return near.part
        }
        let midY = y(s.mid, h)
        if p.x > CGFloat(s.p2) * w, p.x < CGFloat(s.p3) * w, abs(p.y - midY) < 8 { return .line }
        if s.hasIn, p.x < CGFloat(s.p1) * w, abs(p.y - y(s.start, h)) < 8 { return .startLine }
        if s.hasOut, p.x > CGFloat(s.p4) * w, abs(p.y - y(s.end, h)) < 8 { return .endLine }
        return nil
    }

    private func dot(at p: CGPoint, held: Bool) -> some View {
        let size: CGFloat = held ? 12 : 10
        return Circle().fill(Theme.text).frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Theme.field, lineWidth: 2.5).padding(-2.5))
            .position(p)
            .allowsHitTesting(false)
    }
}
