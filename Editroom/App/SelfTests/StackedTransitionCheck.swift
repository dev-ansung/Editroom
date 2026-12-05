import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: stacked transitions.
extension SelfTest {
    /// A transition at a cut on V1 carries to the picture clips stacked above that cut: a pair of V2 halves crosses over
    /// with the shot below instead of cutting, a dip takes them to black too, and a wipe crosses both tracks together.
    @MainActor static func stackedTransitionCheck() async -> Bool {
        let size = CGSize(width: 320, height: 180)
        let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func project(_ kind: TransitionKind, pair: Bool = true) -> (Project, Clip) {
            var p = Project()
            p.width = Int(size.width); p.height = Int(size.height); p.fps = 30
            let v1 = p.videoTracks[0].id, v2 = p.videoTracks[1].id
            var a = Clip(trackID: v1, kind: .solid, start: 0, duration: 2), b = Clip(trackID: v1, kind: .solid, start: 2, duration: 2)
            a.color = RGBA(r: 0.5, g: 0.5, b: 0.5, a: 1); b.color = a.color
            b.transitionIn = Transition(kind: kind, duration: 0.5)
            var left = Clip(trackID: v2, kind: .solid, start: 0, duration: 2), right = Clip(trackID: v2, kind: .solid, start: 2, duration: 2)
            left.color = RGBA(r: 1, g: 0, b: 0, a: 1); right.color = RGBA(r: 0, g: 0, b: 1, a: 1)
            var title = Clip(trackID: v2, kind: .text, start: 2, duration: 2)
            title.text.string = "T"
            p.clips = [a, b, left] + (pair ? [right] : [])
            return (p, title)
        }
        func pixel(_ p: Project, at t: Double, x: Int) -> (r: Int, g: Int, b: Int) {
            guard let built = CompositionBuilder.build(project: p, media: MediaStore(), renderSize: size, includeAudio: false) else { return (0, 0, 0) }
            let frame = TimelineCompositor.compose(built.scrubInstruction, at: t, output: size) { _, _ in nil }
            var px = [UInt8](repeating: 0, count: 4)
            ctx.render(frame, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: 90, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return (Int(px[0]), Int(px[1]), Int(px[2]))
        }
        let dissolve = project(.dissolve).0
        let crossing = pixel(dissolve, at: 1.75, x: 160), before = pixel(dissolve, at: 1.2, x: 160), after = pixel(dissolve, at: 2.2, x: 160)
        let blends = crossing.r > 60 && crossing.b > 60 && before.b < 10 && after.r < 10
        let dip = project(.dipToBlack).0
        let dark = pixel(dip, at: 1.99, x: 160), lit = pixel(dip, at: 1.2, x: 160)
        let dips = max(dark.r, dark.b) < 60 && lit.r > 200
        let wipe = project(.wipe).0
        let wl = pixel(wipe, at: 1.75, x: 40), wr = pixel(wipe, at: 1.75, x: 280)
        let wipes = wl.b > 200 && wl.r < 10 && wr.r > 200 && wr.b < 10
        let alone = pixel(project(.dissolve, pair: false).0, at: 1.75, x: 160)
        let fades = alone.r > 140 && alone.r < 240 && alone.g > 30
        let (withTitle, title) = project(.dissolve)
        let titleStays = withTitle.transitionPlan(title, previous: nil, next: nil, cuts: withTitle.stackedCuts()).reveal == nil
        let good = blends && dips && wipes && fades && titleStays
        log("STACKED TRANSITION \(good ? "OK" : "FAIL") dissolve=\(blends) dip=\(dips) wipe=\(wipes) alone=\(fades) title=\(titleStays)" +
            " (crossing \(crossing) before \(before) after \(after); dip \(dark) lit \(lit); wipe \(wl) \(wr); alone \(alone))")
        return good
    }
}
