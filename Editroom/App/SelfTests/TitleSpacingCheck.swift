import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: title letter and line spacing.
extension SelfTest {
    /// Letter spacing: a spaced title is wider and a tight one narrower than plain, a spaced title stays centred on
    /// its x (no space after the last letter), and titles saved before spacing existed open without it.
    @MainActor static func titleSpacingCheck() -> Bool {
        let size = CGSize(width: 1920, height: 1080)
        let ctx = CIContext()
        var plain = TextStyle()
        plain.string = "SPACE"
        var wide = plain, tight = plain
        wide.letterSpacing = 30
        tight.letterSpacing = -10
        /// The letters' left and right edges in the frame, in pixels.
        func edges(_ style: TextStyle) -> (Int, Int)? {
            guard let img = TextRenderer.image(style, renderSize: size),
                  let cg = ctx.createCGImage(img, from: CGRect(origin: .zero, size: size)),
                  let data = cg.dataProvider?.data as Data? else { return nil }
            let row = cg.bytesPerRow
            var lo = Int.max, hi = Int.min
            for y in stride(from: 0, to: cg.height, by: 2) { for x in 0..<cg.width where data[y * row + x * 4 + 3] > 128 {
                lo = min(lo, x); hi = max(hi, x)
            } }
            return lo <= hi ? (lo, hi) : nil
        }
        let (p, w, t) = (edges(plain), edges(wide), edges(tight))
        let widths = p.flatMap { p in w.flatMap { w in t.map { t in (p.1 - p.0, w.1 - w.0, t.1 - t.0) } } }
        let ordered = widths.map { $0.1 > $0.0 + 100 && $0.2 < $0.0 - 20 } ?? false
        let centre: Double = w.map { Double($0.0 + $0.1) / 2 - Double(size.width) / 2 } ?? Double.infinity
        let centred = abs(centre) < 3
        let saved = try? JSONEncoder().encode(plain)
        let opens = saved.flatMap { try? JSONDecoder().decode(TextStyle.self, from: $0) }.map { $0.letterSpacing == nil && $0.kern(atSize: 100) == 0 } ?? false
        let kept = (try? JSONDecoder().decode(TextStyle.self, from: JSONEncoder().encode(wide)))?.letterSpacing == 30
        let good = ordered && centred && opens && kept
        log("TITLE SPACING \(good ? "OK" : "FAIL") ordered=\(ordered) centred=\(centred) (off by \(String(format: "%.1f", centre)) px) opens=\(opens) kept=\(kept) widths=\(widths.map { "\($0.0) \($0.1) \($0.2)" } ?? "none")")
        return good
    }
}
