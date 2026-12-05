import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: layer coverage.
extension SelfTest {
    /// Every stored part of a layer has a coverage rule, and culling answers as it always has.
    static func layerCoverageCheck() -> Bool {
        let tid = UUID()
        func layer(_ edit: (inout Clip) -> Void = { _ in }, covers: Bool = true, plan: TransitionPlan = TransitionPlan()) -> RenderLayer {
            var clip = Clip(trackID: tid, kind: .image, start: 0, duration: 4)
            edit(&clip)
            return RenderLayer(clip: clip, source: .color(.red), plan: plan, fillsCanvas: covers)
        }
        let filled = BackgroundFill(blur: 0, dim: 20)
        var wipe = TransitionPlan()
        wipe.reveal = TransitionEdge(start: 0, end: 2, kind: .wipe)
        let cases: [(String, RenderLayer, Double, Double, Bool)] = [
            ("plain", layer(), 1, 1, true),
            ("half opacity", layer(), 1, 0.5, false),
            ("short of canvas", layer(covers: false), 1, 1, false),
            ("short of canvas, filled", layer({ $0.backgroundFill = filled }, covers: false), 1, 1, true),
            ("scale 0.5", layer({ $0.transform = ClipTransform(scale: 0.5) }), 1, 1, false),
            ("scale 0.5, filled", layer({ $0.transform = ClipTransform(scale: 0.5); $0.backgroundFill = filled }), 1, 1, true),
            ("rotated", layer({ $0.transform = ClipTransform(rotation: 5) }), 1, 1, false),
            ("zoomed, in margin", layer({ $0.transform = ClipTransform(scale: 1.2, x: 0.05) }), 1, 1, true),
            ("zoomed, past margin", layer({ $0.transform = ClipTransform(keyframes: [TransformKey(time: 0, scale: 1.2, x: 0.2)]) }), 1, 1, false),
            ("masked", layer({ $0.mask = ClipMask() }), 1, 1, false),
            ("wipe under way", layer(plan: wipe), 1, 1, false),
            ("wipe done", layer(plan: wipe), 3, 1, true),
        ]
        let wrong = cases.filter { $0.1.occludesCanvas(at: $0.2, opacity: $0.3) != $0.4 }.map(\.0)
        let probe = layer()
        let stored = Set(Mirror(reflecting: probe).children.compactMap(\.label))
        let ruled = Set(probe.coverage(at: 1).keys)
        let good = wrong.isEmpty && stored == ruled
        log("LAYER COVERAGE \(good ? "OK" : "FAIL") rules=\(stored == ruled) answers=\(wrong.isEmpty)" +
            " (no rule \(stored.subtracting(ruled).sorted()); no property \(ruled.subtracting(stored).sorted()); wrong \(wrong))")
        return good
    }
}
