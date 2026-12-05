import Foundation

extension RenderLayer {
    /// How one part of a layer bears on whether it covers the whole frame.
    enum Coverage {
        case keeps
        case leavesEdges
        case seeThrough
        case fillsFrame
    }

    /// Every stored property of the layer, with how it bears on covering the frame at `t`.
    func coverage(at t: Double) -> [String: Coverage] {
        let wiping = wipe(at: t) != nil
        return [
            "start": .keeps, "end": .keeps, "fadeStart": .keeps, "fadeEnd": .keeps,
            "fadeIn": .keeps, "fadeOut": .keeps, "inCurve": .keeps, "outCurve": .keeps,
            "source": .keeps, "cube": .keeps, "color": .keeps, "adjust": .keeps,
            "blur": .keeps, "motion": .keeps, "scrub": .keeps,
            "reveal": wiping && reveal?.kind == .wipe ? .seeThrough : .keeps,
            "conceal": wiping && conceal?.kind == .wipe ? .seeThrough : .keeps,
            "fillsCanvas": fillsCanvas ? .keeps : .leavesEdges,
            "transform": transform?.coversFrame(at: t - fadeStart) ?? true ? .keeps : .leavesEdges,
            "mask": mask == nil ? .keeps : .seeThrough,
            "greenScreen": greenScreen == nil ? .keeps : .seeThrough,
            "dropShadow": dropShadow == nil ? .keeps : .seeThrough,
            "fill": fill == nil ? .keeps : .fillsFrame,
        ]
    }

    /// True when this layer is 100% opaque and covers every pixel of the canvas at time `t`,
    /// allowing the compositor to skip decoding and rendering all layers underneath it.
    func occludesCanvas(at t: Double, opacity: Double) -> Bool {
        guard opacity >= 0.999 else { return false }
        let parts = coverage(at: t).values
        return !parts.contains(.seeThrough) && (parts.contains(.fillsFrame) || !parts.contains(.leavesEdges))
    }
}
