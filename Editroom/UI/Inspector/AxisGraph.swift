import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// An animated move on X or Y, matching `ZoomGraph`: across is the clip, up is position (-reach...+reach,
/// with a dashed centre line at 0). Dots set both timing (left/right) and start/end position (up/down);
/// either flat line drags its start or end position up/down, and the `From` field lets an exact start pixel
/// be typed to match an adjacent clip.
struct AxisGraph: View {
    let clip: Clip
    let move: AxisMove
    /// The clip's target offset (`x` or `y`) in normalized coordinates.
    let target: Double
    /// Half-span of the graph's vertical axis in normalized coordinates.
    let reach: Double
    /// Frame pixel width (for X) or height (for Y) used for readouts and typing.
    let dimension: Double
    /// -1 when zoomed in (matching `ParamRow` where positive X/Y frames right/down), +1 at or below 100%.
    let sign: Double
    let fps: Double
    let onEditing: (Bool) -> Void
    /// Mid-drag: the updated move, updated target offset, and time into clip of the point held.
    let onChange: (AxisMove, Double, Double?) -> Void
    /// One-shot update (mode pills, easing toggle, or typed `From` value).
    let onSet: (AxisMove) -> Void

    private enum Part { case p1, p2, p3, p4, startLine, endLine }
    private enum DragAxis { case horizontal, vertical }
    @State private var dragging: Part?
    @State private var dragAxis: DragAxis?
    @State private var drawn: (move: AxisMove, target: Double)?
    @State private var fromText = ""
    @State private var fromCancelled = false
    @FocusState private var fromFocused: Bool

    private static let height: CGFloat = 76
    private var length: Double { max(clip.duration, 1e-6) }
    private var span: Double { max(reach, 0.05) }

    /// Converts internal normalized offset -> Y coordinate on the graph (display positive is up).
    private func y(_ v: Double, _ h: CGFloat) -> CGFloat {
        let disp = sign * v
        let n = (min(max(disp, -span), span) + span) / (2 * span)
        return 6 + (h - 12) * CGFloat(1 - n)
    }

    /// Converts Y coordinate on the graph -> internal normalized offset (whole pixels).
    private func offset(_ y: CGFloat, _ h: CGFloat) -> Double {
        let n = min(max(Double(1 - (y - 6) / (h - 12)), 0), 1)
        let disp = (n * 2 - 1) * span
        let px = (disp * dimension).rounded()
        return sign * (px / max(dimension, 1)).clamped(to: -span...span)
    }

    private func x(_ t: Double, _ w: CGFloat) -> CGFloat { min(max(5, CGFloat(t / length) * w), w - 5) }

    private func displayString(_ v: Double) -> String {
        "\(Int((sign * v * dimension).rounded()))"
    }

    private func dots(_ m: AxisMove, _ endVal: Double, w: CGFloat, h: CGFloat) -> [(Part, CGPoint)] {
        let yStart = y(m.from, h), yEnd = y(endVal, h)
        var out: [(Part, CGPoint)] = []
        if m.mode != .zoomOut {
            out.append((.p1, CGPoint(x: x(m.p1, w), y: yStart)))
            out.append((.p2, CGPoint(x: x(m.p2, w), y: yEnd)))
        }
        if m.mode != .zoomIn {
            out.append((.p3, CGPoint(x: x(m.p3, w), y: yEnd)))
            out.append((.p4, CGPoint(x: x(m.p4, w), y: yStart)))
        }
        return out
    }

    private func startSpans(_ m: AxisMove) -> [(Double, Double)] {
        switch m.mode {
        case .zoomIn: return [(0, m.p1)]
        case .zoomOut: return [(m.p4, length)]
        case .inOut: return [(0, m.p1), (m.p4, length)]
        }
    }

    private func endSpan(_ m: AxisMove) -> (Double, Double) {
        switch m.mode {
        case .zoomIn: return (m.p2, length)
        case .zoomOut: return (0, m.p3)
        case .inOut: return (m.p2, m.p3)
        }
    }

    private func focusTime(_ part: Part, _ m: AxisMove) -> Double {
        switch part {
        case .p1: return m.p1
        case .p2: return m.p2
        case .p3: return m.p3
        case .p4: return m.p4
        case .startLine: return m.startTime(length: length)
        case .endLine: return m.targetTime(length: length)
        }
    }

    var body: some View {
        let m = drawn?.move ?? move, endVal = drawn?.target ?? target
        VStack(spacing: 5) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        // Dashed centre line (0) for reference.
                        var base = Path()
                        let mid = y(0, h)
                        base.move(to: CGPoint(x: 0, y: mid))
                        base.addLine(to: CGPoint(x: w, y: mid))
                        ctx.stroke(base, with: .color(Theme.ink.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        let line = curve(m, endVal, w: w, h: h)
                        var area = line
                        area.addLine(to: CGPoint(x: w, y: mid))
                        area.addLine(to: CGPoint(x: 0, y: mid))
                        area.closeSubpath()
                        ctx.fill(area, with: .color(Theme.ink.opacity(0.05)))
                        ctx.stroke(line, with: .color(Theme.text), lineWidth: 1.5)
                    }
                    ForEach(dots(m, endVal, w: w, h: h), id: \.0) { part, p in dot(at: p, held: part == dragging) }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if dragging == nil {
                        guard let part = hit(g.startLocation, m, endVal, w: w, h: h) else { return }
                        dragging = part
                        dragAxis = (part == .startLine || part == .endLine) ? .vertical : nil
                        drawn = (m, endVal)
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
                    case (.p1, .horizontal):
                        d.move.p1 = min(t, d.move.p2 - gap)
                    case (.p2, .horizontal):
                        d.move.p2 = min(max(t, d.move.p1 + gap), d.move.mode == .inOut ? d.move.p3 : length)
                    case (.p3, .horizontal):
                        d.move.p3 = max(min(t, d.move.p4 - gap), d.move.mode == .inOut ? d.move.p2 : 0)
                    case (.p4, .horizontal):
                        d.move.p4 = max(t, d.move.p3 + gap)
                    case (.p1, .vertical), (.p4, .vertical), (.startLine, _):
                        d.move.from = offset(g.location.y, h)
                    case (.p2, .vertical), (.p3, .vertical), (.endLine, _):
                        d.target = offset(g.location.y, h)
                    }
                    d.move.p1 = max(0, d.move.p1); d.move.p4 = min(length, d.move.p4)
                    drawn = d
                    onChange(d.move, d.target, focusTime(part, d.move))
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
                        switch hit(p, m, endVal, w: w, h: h) {
                        case .startLine, .endLine: NSCursor.resizeUpDown.set()
                        case nil: NSCursor.arrow.set()
                        default: NSCursor.fourWayArrow.set()
                        }
                    } else {
                        NSCursor.arrow.set()
                    }
                }
            }
            .frame(height: Self.height)
            // Bottom bar: In / In-Out / Out on the left, exact From/To readout in the middle, Smooth / Linear on the right.
            HStack(spacing: 4) {
                ShapeLabels(options: [(ZoomMove.Mode.zoomIn, "In", "Move from start to target"),
                                      (.inOut, "In/Out", "Move to target, hold, and back"),
                                      (.zoomOut, "Out", "Move from target back to start")],
                            picked: m.mode) { nextMode in
                    guard nextMode != m.mode else { return }
                    var d = AxisMove.starter(nextMode, from: m.from, length: length)
                    d.smooth = m.smooth
                    onSet(d)
                }
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    Text(m.mode == .zoomOut ? "To" : "From")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Theme.textFaint)
                    TextField("", text: $fromText)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .focused($fromFocused)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.text)
                        .frame(width: 38)
                        .onSubmit { fromFocused = false }
                        .onExitCommand { fromCancelled = true; fromFocused = false }
                        .onChange(of: fromFocused) { _, focused in
                            if focused {
                                fromCancelled = false
                            } else {
                                if !fromCancelled { commitFrom(m) }
                                fromText = displayString(move.from)
                            }
                        }
                        .onChange(of: move.from) { _, v in
                            if !fromFocused { fromText = displayString(v) }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .inspectorDiscardFocus)) { _ in
                            if fromFocused {
                                fromCancelled = true
                                fromFocused = false
                                fromText = displayString(move.from)
                            }
                        }
                        .onAppear { fromText = displayString(move.from) }
                }
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
                HStack(spacing: 1.5) {
                    ForEach([true, false], id: \.self) { smooth in
                        Button {
                            var d = m; d.smooth = smooth
                            if d != m { onSet(d) }
                        } label: {
                            EaseGlyph(smooth: smooth)
                                .stroke(Theme.text.opacity(m.smooth == smooth ? 1 : 0.55), lineWidth: 1.3)
                                .frame(width: 9, height: 7)
                                .frame(width: 20, height: 15)
                                .background(RoundedRectangle(cornerRadius: 3).fill(m.smooth == smooth ? Theme.ink.opacity(0.14) : .clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(smooth ? "Smooth: eases into and out of each move" : "Linear: moves at an even pace")
                    }
                }
                .padding(1.5)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.bg))
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
    }

    private func commitFrom(_ m: AxisMove) {
        let cleaned = fromText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let px = Double(cleaned), px.isFinite, dimension > 0 else { return }
        var d = m
        d.from = sign * ((px * 10).rounded() / 10 / dimension).clamped(to: -span...span)
        if d != m { onSet(d) }
    }

    private func curve(_ m: AxisMove, _ endVal: Double, w: CGFloat, h: CGFloat) -> Path {
        var path = Path()
        let n = 160
        for i in 0...n {
            let u = Double(i) / Double(n) * length
            let v = m.from + (endVal - m.from) * m.amount(at: u)
            let pt = CGPoint(x: CGFloat(u / length) * w, y: y(v, h))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }

    private func hit(_ p: CGPoint, _ m: AxisMove, _ endVal: Double, w: CGFloat, h: CGFloat) -> Part? {
        var near: (part: Part, d: CGFloat)?
        for (part, at) in dots(m, endVal, w: w, h: h) {
            let d = hypot(p.x - at.x, p.y - at.y)
            if d < 10, d < (near?.d ?? .infinity) { near = (part, d) }
        }
        if let near { return near.part }
        let es = endSpan(m)
        if p.x > x(es.0, w), p.x < x(es.1, w), abs(p.y - y(endVal, h)) < 8 { return .endLine }
        for ss in startSpans(m) {
            if p.x > x(ss.0, w), p.x < x(ss.1, w), abs(p.y - y(m.from, h)) < 8 { return .startLine }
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
