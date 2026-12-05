import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: clip timing.
extension SelfTest {
    /// Every way a clip's timing changes keeps what's set at moments in it on the same picture, and every stored property
    /// of a clip and its framing is listed as either following the timing or not.
    static func clipTimingCheck() -> Bool {
        func listed(_ value: Any, timed: Set<String>, untimed: Set<String>) -> [String] {
            let names = Mirror(reflecting: value).children.compactMap(\.label)
            return names.filter { !timed.contains($0) && !untimed.contains($0) } + Array(timed.intersection(untimed))
        }
        var p = Project()
        p.fps = 30
        let file = MediaAsset(path: "/tmp/Walk.mov", name: "Walk.mov", kind: .video, duration: 20, width: 1920, height: 1080, fps: 30, hasAudio: false)
        p.assets = [file]
        var c = Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: file.id, start: 0, duration: 4, sourceStart: 5)
        var tf = ClipTransform(scale: 0.5)
        tf.keyframes = [TransformKey(time: 0.5, scale: 0.5, x: -0.3, smooth: false), TransformKey(time: 3, scale: 0.5, x: 0.3)]
        tf.zoom = ZoomMove(mode: .zoomIn, p1: 0, p2: 2, p3: 4, p4: 4)
        c.transform = tf
        let unlisted = listed(c, timed: Clip.timedFields, untimed: Clip.untimedFields)
            + listed(tf, timed: ClipTransform.timedFields, untimed: ClipTransform.untimedFields)
        let picture = c.sourceTime(at: 3)
        func lastKey(_ c: Clip) -> Double { c.transform?.keyframes?.last?.time ?? .nan }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }
        func run(_ edit: (inout Project) -> Void) -> Project { var q = p; q.clips = [c]; edit(&q); return q }

        var head = c
        head.trimHead(to: 1)
        let trimmed = near(head.sourceTime(at: head.start + lastKey(head)), picture)
        let right = run { _ = $0.split(ids: [c.id], at: 2) }.clips.first { $0.start > 1 }
        let split = right.map { near($0.sourceTime(at: $0.start + lastKey($0)), picture) } ?? false

        let fast = run { $0.setSpeed(ids: [c.id], speed: 2) }.clips[0]
        let keys = fast.transform?.keyframes?.map(\.time) ?? []
        let doubled = near(fast.duration, 2) && keys.count == 2 && near(keys[0], 0.25) && near(keys[1], 1.5)
            && near(fast.transform?.zoom?.p2 ?? 0, 1) && near(fast.sourceTime(at: fast.start + keys[1]), picture)
        let slow = run { $0.setSpeed(ids: [c.id], speed: 0.5) }.clips[0].transform?.keyframes?.map(\.time) ?? []
        let halved = slow.count == 2 && near(slow[0], 1) && near(slow[1], 6)
        let ramped = run { $0.setRamp(ids: [c.id], speed: 1, points: (0, 0.5, 0.5, 0.5), start: 4, end: 1) }.clips[0]
        let ramp = ramped.isRamped && !near(lastKey(ramped), 3) && abs(ramped.sourceTime(at: ramped.start + lastKey(ramped)) - picture) < 1e-3

        let back = run { $0.setReversed([c.id], backwards: true) }
        let r = back.clips[0]
        let rKeys = r.transform?.keyframes ?? []
        let reversedOnPicture = rKeys.count == 2 && near(rKeys[0].time, 1) && near(file.duration - r.sourceTime(at: r.start + rKeys[0].time), picture)
        let easing = rKeys.count == 2 && rKeys[1].smooth && r.transform?.zoom?.mode == .zoomOut
            && near(r.transform?.zoom?.p3 ?? 0, 2) && near(r.transform?.zoom?.p4 ?? 0, 4)
        var again = back
        again.setReversed([c.id], backwards: false)
        let roundTrip = again.clips[0].transform == tf && near(again.clips[0].sourceStart, c.sourceStart)

        let pasted = tf.retimed(.scaled(from: 4, to: 2)).keyframes?.map(\.time) ?? []
        let fits = pasted == [0.25, 1.5]
        let frozen = run { $0.insertFreeze(of: c, at: 2, hold: 1) }.clips.first { $0.isFreeze }
        let holds = frozen?.transform?.keyframes == nil && frozen?.transform?.zoom == nil
            && near(frozen?.transform?.x ?? 9, tf.at(2)?.x ?? 0) && abs(tf.at(2)?.x ?? 0) > 0.01

        let good = unlisted.isEmpty && trimmed && split && doubled && halved && ramp && reversedOnPicture && easing && roundTrip && fits && holds
        log("CLIP TIMING \(good ? "OK" : "FAIL") listed=\(unlisted.isEmpty) trim=\(trimmed) split=\(split) faster=\(doubled) slower=\(halved)" +
            " ramp=\(ramp) reverse=\(reversedOnPicture) reverseEasing=\(easing) roundTrip=\(roundTrip) paste=\(fits) freeze=\(holds)" +
            " (unlisted \(unlisted), keys at 2x \(keys), at 0.5x \(slow), reversed \(rKeys.map(\.time)), pasted \(pasted))")
        return good
    }
}
