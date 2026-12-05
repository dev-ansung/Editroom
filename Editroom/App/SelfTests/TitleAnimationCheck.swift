import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: title animation.
extension SelfTest {
    /// Title animation, through the composition: a rise comes up from below while fading in and settles; a drop exit
    /// goes down while fading out; a pop starts smaller; a typewriter shows part of the title halfway; a title too short
    /// for both shortens them; titles saved before animation existed open without it.
    @MainActor static func titleAnimationCheck() async -> Bool {
        let size = CGSize(width: 320, height: 180)
        let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        /// The title's white ink at time t: how many pixels, their mean height (pixels from the top), the brightest, how wide.
        func ink(_ animation: TitleAnimation, _ text: String, at t: Double) -> (count: Int, y: Double, peak: Int, width: Int) {
            var p = Project()
            p.width = Int(size.width); p.height = Int(size.height); p.fps = 30
            var title = Clip(trackID: p.videoTracks[0].id, kind: .text, start: 0, duration: 2)
            title.text.string = text
            title.text.size = 200
            title.text.animation = animation
            p.clips = [title]
            guard let built = CompositionBuilder.build(project: p, media: MediaStore(), renderSize: size, includeAudio: false) else { return (0, 0, 0, 0) }
            let frame = TimelineCompositor.compose(built.scrubInstruction, at: t, output: size) { _, _ in nil }
            let w = Int(size.width), h = Int(size.height)
            var px = [UInt8](repeating: 0, count: w * h * 4)
            ctx.render(frame, toBitmap: &px, rowBytes: w * 4, bounds: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: nil)
            let peak = Int(px.enumerated().filter { $0.offset % 4 == 0 }.map(\.element).max() ?? 0)
            // Ink is what's at least a third as bright as the brightest, so a faint frame is measured as well.
            let cut = max(8, peak / 3)
            var count = 0, ySum = 0, lo = Int.max, hi = Int.min
            for y in 0..<h { for x in 0..<w where Int(px[(y * w + x) * 4]) > cut {
                count += 1; ySum += y; lo = min(lo, x); hi = max(hi, x)
            } }
            // The bitmap's first row is the top of the frame.
            return (count, count > 0 ? Double(ySum) / Double(count) : 0, peak, lo <= hi ? hi - lo : 0)
        }
        var a = TitleAnimation()
        a.entrance = .rise; a.exit = .drop; a.inDuration = 0.6; a.outDuration = 0.4
        let settled = ink(a, "TITLE", at: 1), rising = ink(a, "TITLE", at: 0.2), first = ink(a, "TITLE", at: 0), leaving = ink(a, "TITLE", at: 1.85)
        let rise = first.count == 0 && rising.count > 0 && rising.y > settled.y + 2 && rising.peak < settled.peak - 20
            && leaving.y > settled.y + 1 && leaving.peak < settled.peak - 20
        var pop = TitleAnimation(); pop.entrance = .pop
        let popStart = ink(pop, "TITLE", at: 0.06).width, popEnd = ink(pop, "TITLE", at: 1).width
        let popOK = popStart > 0 && popStart < popEnd - 4
        var typing = TitleAnimation(); typing.entrance = .typewriter; typing.inDuration = 1
        let half = ink(typing, "ABCDEFGH", at: 0.55).count, whole = ink(typing, "ABCDEFGH", at: 1.5).count
        let typed = whole > 0 && Double(half) > 0.3 * Double(whole) && Double(half) < 0.8 * Double(whole)
        let short = TitleMotion(animation: a, steps: []).state(at: 0.3, start: 0, end: 0.5, height: 100).alpha > 0.99
        let opens = (try? JSONDecoder().decode(TextStyle.self, from: JSONEncoder().encode(TextStyle())))?.animation == nil
        let kept = (try? JSONDecoder().decode(TitleAnimation.self, from: JSONEncoder().encode(a))) == a
        let good = rise && popOK && typed && short && opens && kept
        log("TITLE ANIMATION \(good ? "OK" : "FAIL") rise+drop=\(rise) pop=\(popOK) typewriter=\(typed) short=\(short) opens=\(opens) kept=\(kept)" +
            " (y settled \(String(format: "%.1f", settled.y)) rising \(String(format: "%.1f", rising.y)) leaving \(String(format: "%.1f", leaving.y)); peak \(settled.peak) \(rising.peak) \(leaving.peak); typed \(half)/\(whole); pop width \(popStart)/\(popEnd))")
        return good
    }
}
