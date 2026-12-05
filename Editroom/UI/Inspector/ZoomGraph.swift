import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The zoom on Scale, drawn like the speed ramp: across is the clip, up is the scale, from the full frame
/// (100%) at the bottom to the zoomed-in Scale. The dots set when each move starts and ends; the top line sets
/// the Scale. Along the bottom: In, In/Out, Out; and smooth or even moves.
struct ZoomGraph: View {
    let clip: Clip
    let zoom: ZoomMove
    let scale: Double
    let fps: Double
    let onEditing: (Bool) -> Void
    /// Mid-drag: the zoom, the scale, and the time into the clip of the dot held (nil for vertical drags).
    let onChange: (ZoomMove, Double, Double?) -> Void
    /// A change made in one go (the buttons or typed From/To value).
    let onSet: (ZoomMove) -> Void

    private enum Part { case p1, p2, p3, p4, startLine, line }
    private enum DragAxis { case horizontal, vertical }
    @State private var dragging: Part?
    @State private var dragAxis: DragAxis?
    @State private var drawn: (zoom: ZoomMove, scale: Double)?
    @State private var fromText = ""
    @State private var fromCancelled = false
    @FocusState private var fromFocused: Bool

    private static let height: CGFloat = 76
    /// Graph vertical bounds held during a drag so it doesn't rescale under the pointer.
    @State private var dragBounds: (lo: Double, top: Double)?
    /// The highest top shown for this clip: the graph steps up when a zoom needs more room, never back down.
    @State private var keptTop = 0.0

    /// The graph's height in fixed steps: 300%, then 500%, then 1000%. A zoom at (or dragged to) a step's
    /// top moves the graph up to the next.
    private static func step(for scale: Double) -> Double {
        [3.0, 5.0].first { scale < $0 * 0.97 } ?? ParamSpec.scale.range.upperBound
    }

    private var length: Double { max(clip.duration, 1e-6) }

    private var bounds: (lo: Double, top: Double) {
        if let dragBounds { return dragBounds }
        let hi = max(scale, zoom.startScale)
        let lo = min(1.0, min(scale, zoom.startScale))
        return (max(ParamSpec.scale.range.lowerBound, lo < 0.99 ? lo * 0.85 : 1.0), max(Self.step(for: hi), keptTop))
    }

    private func y(_ v: Double, _ h: CGFloat) -> CGFloat {
        let b = bounds
        let n = (log(min(max(v, b.lo), b.top)) - log(b.lo)) / max(1e-6, log(b.top) - log(b.lo))
        return 6 + (h - 12) * CGFloat(1 - n)
    }

    private func scaleFromY(_ y: CGFloat, _ h: CGFloat) -> Double {
        let b = bounds
        let n = Double(1 - (y - 6) / (h - 12))
        let v = exp(log(b.lo) + min(1, max(0, n)) * (log(b.top) - log(b.lo)))
        // Gentle snap toward 100%.
        if abs(v - 1.0) < 0.04 { return 1.0 }
        return max(ParamSpec.scale.range.lowerBound, (v * 100).rounded() / 100)
    }

    private func x(_ t: Double, _ w: CGFloat) -> CGFloat { min(max(5, CGFloat(t / length) * w), w - 5) }

    private func time(_ part: Part, _ z: ZoomMove) -> Double {
        switch part {
        case .p1: return z.p1
        case .p2: return z.p2
        case .p3: return z.p3
        case .p4: return z.p4
        case .startLine: return z.mode == .zoomOut ? min(max(z.p4, 0), max(0, length - 1e-3)) : min(max(z.p1, 0), max(0, length - 1e-3))
        case .line: return z.mode == .zoomOut ? z.p3 : z.p2
        }
    }

    /// The dots this mode has, and where each sits.
    private func dots(_ z: ZoomMove, _ s: Double, w: CGFloat, h: CGFloat) -> [(Part, CGPoint)] {
        let yEnd = y(s, h), yStart = y(z.startScale, h)
        var out: [(Part, CGPoint)] = []
        if z.mode != .zoomOut {
            out.append((.p1, CGPoint(x: x(z.p1, w), y: yStart)))
            out.append((.p2, CGPoint(x: x(z.p2, w), y: yEnd)))
        }
        if z.mode != .zoomIn {
            out.append((.p3, CGPoint(x: x(z.p3, w), y: yEnd)))
            out.append((.p4, CGPoint(x: x(z.p4, w), y: yStart)))
        }
        return out
    }

    private func startSpans(_ z: ZoomMove) -> [(Double, Double)] {
        switch z.mode {
        case .zoomIn: return [(0, z.p1)]
        case .zoomOut: return [(z.p4, length)]
        case .inOut: return [(0, z.p1), (z.p4, length)]
        }
    }

    var body: some View {
        let z = drawn?.zoom ?? zoom, s = drawn?.scale ?? scale
        VStack(spacing: 5) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        // The full frame (100%), for reference.
                        var base = Path()
                        let refY = y(1, h)
                        base.move(to: CGPoint(x: 0, y: refY))
                        base.addLine(to: CGPoint(x: w, y: refY))
                        ctx.stroke(base, with: .color(Theme.ink.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        let line = curve(z, s, w: w, h: h)
                        var area = line
                        area.addLine(to: CGPoint(x: w, y: refY))
                        area.addLine(to: CGPoint(x: 0, y: refY))
                        area.closeSubpath()
                        ctx.fill(area, with: .color(Theme.ink.opacity(0.05)))
                        ctx.stroke(line, with: .color(Theme.text), lineWidth: 1.5)
                    }
                    ForEach(dots(z, s, w: w, h: h), id: \.0) { part, p in dot(at: p, held: part == dragging) }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if dragging == nil {
                        guard let part = hit(g.startLocation, z, s, w: w, h: h) else { return }
                        dragBounds = bounds
                        dragging = part
                        dragAxis = (part == .line || part == .startLine) ? .vertical : nil
                        drawn = (z, s)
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
                    var t = Double(min(max(0, g.location.x), w) / w) * length
                    if g.location.x < 6 { t = 0 }
                    if g.location.x > w - 6 { t = length }
                    t = (t * fps).rounded() / fps
                    let gap = 1 / fps
                    switch (part, axis) {
                    case (.p1, .horizontal): d.zoom.p1 = min(t, d.zoom.p2 - gap)
                    case (.p2, .horizontal): d.zoom.p2 = min(max(t, d.zoom.p1 + gap), d.zoom.mode == .inOut ? d.zoom.p3 : length)
                    case (.p3, .horizontal): d.zoom.p3 = max(min(t, d.zoom.p4 - gap), d.zoom.mode == .inOut ? d.zoom.p2 : 0)
                    case (.p4, .horizontal): d.zoom.p4 = max(t, d.zoom.p3 + gap)
                    case (.p1, .vertical), (.p4, .vertical), (.startLine, _):
                        let next = scaleFromY(g.location.y, h)
                        d.zoom.from = abs(next - 1) < 1e-4 ? nil : next
                    case (.p2, .vertical), (.p3, .vertical), (.line, _):
                        d.scale = scaleFromY(g.location.y, h)
                    }
                    d.zoom.p1 = max(0, d.zoom.p1); d.zoom.p4 = min(length, d.zoom.p4)
                    drawn = d
                    onChange(d.zoom, d.scale, axis == .vertical ? time(part, d.zoom) : time(part, d.zoom))
                }.onEnded { _ in
                    guard dragging != nil else { return }
                    if let d = drawn { keptTop = max(keptTop, Self.step(for: max(d.scale, d.zoom.startScale)), dragBounds?.top ?? 0) }
                    dragging = nil
                    dragAxis = nil
                    drawn = nil
                    dragBounds = nil
                    NSCursor.arrow.set()
                    onEditing(false)
                })
                .onContinuousHover { phase in
                    guard dragging == nil else { return }
                    if case .active(let p) = phase {
                        switch hit(p, z, s, w: w, h: h) {
                        case .line, .startLine: NSCursor.resizeUpDown.set()
                        case nil: NSCursor.arrow.set()
                        default: NSCursor.fourWayArrow.set()
                        }
                    } else {
                        NSCursor.arrow.set()
                    }
                }
            }
            .frame(height: Self.height)
            // The shapes on the left, From/To scale in the middle, smooth or linear on the right.
            HStack(spacing: 4) {
                modes(z)
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    Text(z.mode == .zoomOut ? "To" : "From")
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
                                if !fromCancelled { commitFrom(z) }
                                fromText = "\(Int((zoom.startScale * 100).rounded()))%"
                            }
                        }
                        .onChange(of: zoom.startScale) { _, v in
                            if !fromFocused { fromText = "\(Int((v * 100).rounded()))%" }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .inspectorDiscardFocus)) { _ in
                            if fromFocused {
                                fromCancelled = true
                                fromFocused = false
                                fromText = "\(Int((zoom.startScale * 100).rounded()))%"
                            }
                        }
                        .onAppear { fromText = "\(Int((z.startScale * 100).rounded()))%" }
                }
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
                easing(z)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
    }

    private func commitFrom(_ z: ZoomMove) {
        let cleaned = fromText.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pct = Double(cleaned), pct.isFinite else { return }
        let next = (pct / 100).clamped(to: ParamSpec.scale.range)
        var d = z
        d.from = abs(next - 1) < 1e-4 ? nil : next
        if d != z { onSet(d) }
    }

    /// In, In/Out, Out.
    private func modes(_ z: ZoomMove) -> some View {
        ShapeLabels(options: [(ZoomMove.Mode.zoomIn, "In", "Zoom in"),
                              (.inOut, "In/Out", "Zoom in, hold, and back out"),
                              (.zoomOut, "Out", "Zoom out")],
                    picked: z.mode) { pick($0) }
    }

    /// Smooth (eased) or even moves.
    private func easing(_ z: ZoomMove) -> some View {
        HStack(spacing: 1.5) {
            ForEach([true, false], id: \.self) { smooth in
                Button {
                    var d = z; d.smooth = smooth
                    if d != z { onSet(d) }
                } label: {
                    EaseGlyph(smooth: smooth)
                        .stroke(Theme.text.opacity(z.smooth == smooth ? 1 : 0.55), lineWidth: 1.3)
                        .frame(width: 9, height: 7)
                        .frame(width: 20, height: 15)
                        .background(RoundedRectangle(cornerRadius: 3).fill(z.smooth == smooth ? Theme.ink.opacity(0.14) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(smooth ? "Smooth: eases into and out of each move" : "Linear: moves at an even pace")
            }
        }
        .padding(1.5)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
    }

    /// Another mode, starting fresh for it (keeping smooth or linear and starting scale).
    private func pick(_ m: ZoomMove.Mode) {
        guard m != zoom.mode else { return }
        var d = ZoomMove.starter(m, length: length)
        d.smooth = zoom.smooth
        d.from = zoom.from
        onSet(d)
    }

    /// Where the top line runs, between the dots at the zoomed-in scale.
    private func lineSpan(_ z: ZoomMove) -> (Double, Double) {
        switch z.mode {
        case .zoomIn: (z.p2, length)
        case .zoomOut: (0, z.p3)
        case .inOut: (z.p2, z.p3)
        }
    }

    private func curve(_ z: ZoomMove, _ s: Double, w: CGFloat, h: CGFloat) -> Path {
        var path = Path()
        let n = 160
        let s0 = max(z.startScale, 1e-3), s1 = max(s, 1e-3)
        for i in 0...n {
            let u = Double(i) / Double(n) * length
            let v = exp(log(s0) + (log(s1) - log(s0)) * z.amount(at: u))
            let pt = CGPoint(x: CGFloat(u / length) * w, y: y(v, h))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }

    private func hit(_ p: CGPoint, _ z: ZoomMove, _ s: Double, w: CGFloat, h: CGFloat) -> Part? {
        var near: (part: Part, d: CGFloat)?
        for (part, at) in dots(z, s, w: w, h: h) {
            let d = hypot(p.x - at.x, p.y - at.y)
            if d < 10, d < (near?.d ?? .infinity) { near = (part, d) }
        }
        if let near { return near.part }
        let span = lineSpan(z)
        if p.x > x(span.0, w), p.x < x(span.1, w), abs(p.y - y(s, h)) < 8 { return .line }
        for ss in startSpans(z) {
            if p.x > x(ss.0, w), p.x < x(ss.1, w), abs(p.y - y(z.startScale, h)) < 8 { return .startLine }
        }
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
