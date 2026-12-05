import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Levels' histogram: the tones of the clip's own picture at the playhead (before Levels), with the black and white
/// points marked and what's past them shaded.
/// Histograms made for Levels, by the frame they're of: shown as soon as each is ready.
@MainActor
final class Histograms: ObservableObject {
    static let shared = Histograms()
    @Published private(set) var made: [String: [Double]] = [:]

    func set(_ key: String, _ bins: [Double]) {
        if made.count > 64 { made.removeAll() }
        made[key] = bins
    }
}

/// A thin strip over one of Levels' lines that shows the resize cursor while the pointer is on it, as the panel
/// dividers do. It has no gesture of its own, so a drag from it reaches the graph's.
private struct LineHoverStrip: View {
    @State private var hovering = false

    var body: some View {
        Color.clear
            .frame(width: 12)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != hovering else { return }
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear { if hovering { hovering = false; NSCursor.pop() } }
    }
}

struct LevelsHistogram: View {
    let model: EditorModel
    let clip: Clip
    let black: Double
    let white: Double
    /// The middle (grey) line, 0...255: where the input that comes out mid-grey is.
    var mid: Double = 127.5
    /// A line dragged: the new black point or white point (the other nil), 0...255.
    var onChange: (Double?, Double?) -> Void = { _, _ in }
    /// The middle line dragged to here, 0...255.
    var onMid: (Double) -> Void = { _ in }
    var onEnd: () -> Void = {}
    @ObservedObject private var store = Histograms.shared
    /// The line being dragged: 0 black, 1 white, 2 the middle.
    @State private var grabbed: Int?
    /// A drag that started away from both lines: it moves neither.
    @State private var missed = false

    /// The frame it's of: the clip's file at the playhead (or its middle, with the playhead elsewhere).
    private var frameKey: (key: String, time: Double) {
        let t = model.playhead >= clip.start && model.playhead < clip.end ? model.playhead : (clip.start + clip.end) / 2
        let source = clip.kind == .image ? 0 : clip.sourceTime(at: t)
        return ("\(clip.assetID?.uuidString ?? "")@\(Int((source * 1000).rounded()))", source)
    }

    var body: some View {
        let bins = store.made[frameKey.key] ?? []
        Canvas { ctx, size in
            let w = size.width, h = size.height
            if !bins.isEmpty, let top = bins.max(), top > 0 {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h))
                for (i, v) in bins.enumerated() {
                    let x = w * CGFloat(i) / CGFloat(bins.count - 1)
                    // Square-rooted, so the quieter tones still show beside a tall peak.
                    path.addLine(to: CGPoint(x: x, y: h - h * 0.92 * CGFloat((v / top).squareRoot())))
                }
                path.addLine(to: CGPoint(x: w, y: h))
                path.closeSubpath()
                ctx.fill(path, with: .color(Theme.ink.opacity(0.32)))
            }
            let bx = w * CGFloat(black / 255), wx = w * CGFloat(white / 255)
            ctx.fill(Path(CGRect(x: 0, y: 0, width: bx, height: h)), with: .color(.black.opacity(0.4)))
            ctx.fill(Path(CGRect(x: wx, y: 0, width: w - wx, height: h)), with: .color(.black.opacity(0.4)))
            ctx.fill(Path(CGRect(x: bx - 0.5, y: 0, width: 1, height: h)), with: .color(Theme.textDim))
            ctx.fill(Path(CGRect(x: wx - 0.5, y: 0, width: 1, height: h)), with: .color(Theme.textDim))
            // The middle line, fainter: it's between the two.
            let mx = w * CGFloat(mid / 255)
            ctx.fill(Path(CGRect(x: mx - 0.5, y: 0, width: 1, height: h)), with: .color(Theme.textDim.opacity(0.55)))
        }
        .frame(height: 64)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                // The resize cursor on each line.
                ForEach(0..<3, id: \.self) { i in
                    LineHoverStrip()
                        .frame(height: geo.size.height)
                        .position(x: geo.size.width * CGFloat([black, white, mid][i] / 255), y: geo.size.height / 2)
                }
            }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let w = max(1, geo.size.width)
                        guard !missed else { return }
                        if grabbed == nil {
                            // Only from on a line, as its handle.
                            guard let l = line(near: g.startLocation.x, width: w) else { missed = true; return }
                            grabbed = l
                        }
                        // Held through the drag, even off the line.
                        NSCursor.resizeLeftRight.set()
                        let exact = min(max(g.location.x / w, 0), 1) * 255
                        let v = exact.rounded()
                        switch grabbed {
                        case 0: onChange(min(v, 254), nil)
                        case 1: onChange(nil, max(v, 1))
                        default: onMid(exact)
                        }
                    }
                    .onEnded { _ in
                        if grabbed != nil { onEnd() }
                        grabbed = nil
                        missed = false
                    })
        })
        .task(id: frameKey.key) { await load() }
    }

    /// The line within a few points of `x`: 0 black, 1 white, 2 the middle (the nearest when more than one is; black or
    /// white over the middle when they're level).
    private func line(near x: CGFloat, width w: CGFloat) -> Int? {
        let d = [black, white, mid].map { abs(x - w * $0 / 255) }
        guard let i = d.indices.min(by: { d[$0] < d[$1] }), d[i] <= 6 else { return nil }
        return i
    }

    /// The frame asked for, and waited on (up to a few seconds) while it's made; ready, the histogram shows at once.
    private func load() async {
        let (key, time) = frameKey
        guard store.made[key] == nil else { return }
        for _ in 0..<40 {
            let image: CGImage? = clip.kind == .image ? model.media.still(clip.assetID)
                : clip.assetID.flatMap { model.media.thumbnail(asset: $0, time: time) }
            if let image {
                store.set(key, Self.histogram(image))
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
        }
    }

    /// 64 bins of brightness (Rec. 709 weights), from a small copy of the picture.
    static func histogram(_ image: CGImage) -> [Double] {
        let w = 96, h = max(1, Int(Double(w) * Double(image.height) / Double(max(1, image.width))))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return [] }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var bins = [Double](repeating: 0, count: 64)
        for i in 0..<(w * h) {
            let y = 0.2126 * Double(px[i * 4]) + 0.7152 * Double(px[i * 4 + 1]) + 0.0722 * Double(px[i * 4 + 2])
            bins[min(63, Int(y / 4))] += 1
        }
        return bins
    }
}
