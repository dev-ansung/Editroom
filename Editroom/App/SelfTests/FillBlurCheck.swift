import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: background fill and blur.
extension SelfTest {
    // Background fill: a portrait picture (red left half, blue right) in a wide frame has its blurred copy beside it
    // instead of black, red to the left and blue to the right, darkened by Dim; it stays put when the picture is
    // scaled down, and the clip then covers the frame. Blur softens an edge. Both are saved; switched off, not drawn.
    static func fillBlurCheck() -> Bool {
        let size = CGSize(width: 200, height: 100)
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 75, y: 0, width: 25, height: 100))
        let blue = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: 100, y: 0, width: 25, height: 100))
        let picture = blue.composited(over: red)
        let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func frame(_ clip: Clip) -> CIImage {
            let ins = TimelineInstruction(timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: 2, preferredTimescale: 600)),
                                          layers: [RenderLayer(clip: clip, source: .image(picture))], trackIDs: [], canvas: size)
            return TimelineCompositor.compose(ins, at: 1, output: size) { _, _ in nil }
        }
        func pixel(_ img: CIImage, _ x: Int, _ y: Int) -> [Double] {
            var px = [UInt8](repeating: 0, count: 4)
            ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return px.map { Double($0) / 255 }
        }
        var plain = Clip(trackID: UUID(), kind: .image, start: 0, duration: 2)
        var filled = plain
        filled.backgroundFill = BackgroundFill(blur: 0, dim: 20)
        let none = pixel(frame(plain), 10, 50), left = pixel(frame(filled), 10, 50), right = pixel(frame(filled), 190, 50)
        let middle = pixel(frame(filled), 90, 50)
        var smaller = filled
        smaller.transform = ClipTransform(scale: 0.5)
        let stays = pixel(frame(smaller), 10, 50)
        let fillOK = none[0] < 0.02 && none[2] < 0.02
            && abs(left[0] - 0.8) < 0.04 && left[2] < 0.02 && abs(right[2] - 0.8) < 0.04 && right[0] < 0.02
            && middle[0] > 0.98 && abs(stays[0] - 0.8) < 0.04
            && RenderLayer(clip: smaller, source: .image(picture)).occludesCanvas(at: 1, opacity: 1)
            && !RenderLayer(clip: plain, source: .image(picture)).occludesCanvas(at: 1, opacity: 1)
        // White on the left half of a black frame, blurred: the edge goes grey, the far sides stay as they were.
        let edge = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)))
        let blurred = ClipEffects.blur(edge, ClipBlur(amount: 30), canvas: size)
        let atEdge = pixel(blurred, 100, 50)[0], far = pixel(blurred, 5, 50)[0], dark = pixel(blurred, 195, 50)[0]
        let blurOK = atEdge > 0.3 && atEdge < 0.7 && far > 0.95 && dark < 0.05 && blurred.extent == edge.extent
        var off = filled
        off.backgroundFill?.on = false
        off.blur = ClipBlur(on: false)
        let offOK = RenderLayer(clip: off, source: .image(picture)).fill == nil && RenderLayer(clip: off, source: .image(picture)).blur == nil
            && pixel(frame(off), 10, 50)[0] < 0.02
        var title = Clip(trackID: UUID(), kind: .text, start: 0, duration: 1)
        title.backgroundFill = BackgroundFill()
        let footageOnly = RenderLayer(clip: title, source: .color(.black)).fill == nil
        var saved = filled
        saved.blur = ClipBlur(amount: 55)
        let back = try? JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(saved))
        plain.fadeIn = 0
        let old = try? JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(plain))
        let savedOK = back?.backgroundFill == saved.backgroundFill && back?.blur == saved.blur
            && old?.backgroundFill == nil && old?.blur == nil
        let good = fillOK && blurOK && offOK && footageOnly && savedOK
        let detail = [none[0], left[0], right[2], middle[0], stays[0], atEdge, far, dark].map { String(format: "%.2f", $0) }.joined(separator: " ")
        log("FILL+BLUR \(good ? "OK" : "FAIL") fill=\(fillOK) blur=\(blurOK) off=\(offOK) footageOnly=\(footageOnly) saved=\(savedOK) (\(detail))")
        return good
    }
}
