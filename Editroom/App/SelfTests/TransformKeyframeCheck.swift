import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: transform keyframes.
extension SelfTest {
    /// Rotation turns a picture about its centre without hiding what's beneath its corners; keyframes move it over the
    /// clip, eased or even, and stay on their picture when the clip's head is trimmed.
    @MainActor static func transformKeyframeCheck() async -> Bool {
        let size = CGSize(width: 320, height: 180)
        let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func render(_ top: ClipTransform, under: Bool = false, at t: Double, _ points: [(Int, Int)]) -> [(r: Int, b: Int)] {
            var p = Project()
            p.width = Int(size.width); p.height = Int(size.height); p.fps = 30
            var red = Clip(trackID: p.videoTracks[1].id, kind: .solid, start: 0, duration: 2)
            red.color = RGBA(r: 1, g: 0, b: 0, a: 1)
            red.transform = top
            var blue = Clip(trackID: p.videoTracks[0].id, kind: .solid, start: 0, duration: 2)
            blue.color = RGBA(r: 0, g: 0, b: 1, a: 1)
            p.clips = (under ? [blue] : []) + [red]
            guard let built = CompositionBuilder.build(project: p, media: MediaStore(), renderSize: size, includeAudio: false) else { return [] }
            let frame = TimelineCompositor.compose(built.scrubInstruction, at: t, output: size) { _, _ in nil }
            return points.map { pt in
                var px = [UInt8](repeating: 0, count: 4)
                ctx.render(frame, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: pt.0, y: pt.1, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
                return (Int(px[0]), Int(px[2]))
            }
        }
        // Half size, turned a quarter: 90 wide and 160 tall about the centre instead of 160 by 90.
        let turned = render(ClipTransform(scale: 0.5, rotation: 90), at: 1, [(160, 20), (100, 90)])
        let rotates = turned.count == 2 && turned[0].r > 200 && turned[1].r < 20
        // A full-frame picture turned a little leaves its corners open: the track below shows there.
        let corner = render(ClipTransform(rotation: 10), under: true, at: 1, [(1, 1), (160, 90)])
        let uncovered = corner.count == 2 && corner[0].b > 200 && corner[1].r > 200
        var moving = ClipTransform(scale: 0.25)
        moving.keyframes = [TransformKey(time: 0, scale: 0.25, x: -0.3, smooth: false), TransformKey(time: 2, scale: 0.25, x: 0.3, smooth: false)]
        let early = render(moving, at: 0, [(64, 90), (160, 90)]), middle = render(moving, at: 1, [(64, 90), (160, 90)])
        let moves = early.count == 2 && early[0].r > 200 && early[1].r < 20 && middle[0].r < 20 && middle[1].r > 200
        let even = moving.keyed(at: 0.5)?.x ?? 0
        var eased = moving
        eased.keyframes = eased.keyframes!.map { var k = $0; k.smooth = true; return k }
        let smooth = eased.keyed(at: 0.5)?.x ?? 0
        let easing = abs(even - -0.15) < 1e-6 && smooth < even - 0.03
        var clip = Clip(trackID: UUID(), kind: .solid, start: 0, duration: 2)
        clip.transform = moving
        let before = clip.transform?.at(1.2)
        clip.trimHead(to: 0.5)
        let stays = clip.transform?.at(0.7) == before
        let old = try? JSONDecoder().decode(ClipTransform.self, from: Data(#"{"scale":1.5,"x":0.1,"y":0}"#.utf8))
        let opens = old != nil && old?.rotation == nil && old?.keyframes == nil
        let kept = (try? JSONDecoder().decode(ClipTransform.self, from: JSONEncoder().encode(eased))) == eased
        let good = rotates && uncovered && moves && easing && stays && opens && kept
        log("TRANSFORM KEYFRAMES \(good ? "OK" : "FAIL") rotate=\(rotates) corners=\(uncovered) keyframes=\(moves) easing=\(easing) trim=\(stays) opens=\(opens) kept=\(kept)" +
            " (turned \(turned) corner \(corner) early \(early) middle \(middle) x at 0.5 even \(String(format: "%.3f", even)) eased \(String(format: "%.3f", smooth)))")
        return good
    }
}
