import Foundation

/// A change to when a clip's moments play: `map` takes seconds from the clip's start before the change to seconds
/// from its start after it, and `length` is the clip's new duration. Trims, splits, speed changes, reversing and
/// paste each build one, and `Clip.apply` passes it to everything set at moments in the clip.
struct ClipTiming {
    let length: Double
    /// Later moments come earlier, as in a reversed clip.
    let reverses: Bool
    let map: (Double) -> Double

    init(length: Double, reverses: Bool = false, map: @escaping (Double) -> Double) {
        self.length = length
        self.reverses = reverses
        self.map = map
    }

    /// The clip's start moves `d` seconds later.
    static func trimHead(by d: Double, length: Double) -> ClipTiming { ClipTiming(length: length) { $0 - d } }
    /// The clip's end moves; its moments stay put.
    static func trimTail(length: Double) -> ClipTiming { ClipTiming(length: length) { $0 } }
    /// Each moment at the same fraction of a clip of another length.
    static func scaled(from old: Double, to new: Double) -> ClipTiming {
        ClipTiming(length: new) { old > 0 ? $0 * new / old : $0 }
    }
    /// The clip plays its footage the other way.
    static func reversed(length: Double) -> ClipTiming { ClipTiming(length: length, reverses: true) { length - $0 } }
}

/// Something set at moments in a clip, which follows the clip's timing when it changes.
protocol ClipTimed {
    func retimed(_ timing: ClipTiming) -> Self
}

extension ZoomMove.Mode {
    /// The same move played backwards.
    var reversed: ZoomMove.Mode {
        switch self {
        case .zoomIn: return .zoomOut
        case .zoomOut: return .zoomIn
        case .inOut: return .inOut
        }
    }
}

/// The four points of a zoom or X/Y move after `timing`, in order, with the mode they now make.
private func retimedPoints(_ p: (Double, Double, Double, Double), mode: ZoomMove.Mode, _ timing: ClipTiming)
    -> (points: (Double, Double, Double, Double), mode: ZoomMove.Mode) {
    let m = (timing.map(p.0), timing.map(p.1), timing.map(p.2), timing.map(p.3))
    return timing.reverses ? ((m.3, m.2, m.1, m.0), mode.reversed) : (m, mode)
}

extension ZoomMove: ClipTimed {
    func retimed(_ timing: ClipTiming) -> ZoomMove {
        var z = self
        ((z.p1, z.p2, z.p3, z.p4), z.mode) = retimedPoints((p1, p2, p3, p4), mode: mode, timing)
        z.fit(length: timing.length)
        return z
    }
}

extension AxisMove: ClipTimed {
    func retimed(_ timing: ClipTiming) -> AxisMove {
        var m = self
        ((m.p1, m.p2, m.p3, m.p4), m.mode) = retimedPoints((p1, p2, p3, p4), mode: mode, timing)
        m.fit(length: timing.length)
        return m
    }
}

extension Array: ClipTimed where Element == TransformKey {
    /// Each key at its new moment, kept in time order. Reversed, each stretch keeps its easing: a key's `smooth`
    /// belongs to the stretch that ends at it.
    func retimed(_ timing: ClipTiming) -> [TransformKey] {
        var keys = map { k -> TransformKey in var k = k; k.time = timing.map(k.time); return k }
        guard timing.reverses, !keys.isEmpty else { return keys }
        keys.reverse()
        let smooth = keys.map(\.smooth)
        keys[0].smooth = smooth[smooth.count - 1]
        for i in keys.indices.dropFirst() { keys[i].smooth = smooth[i - 1] }
        return keys
    }
}

extension ClipTransform: ClipTimed {
    func retimed(_ timing: ClipTiming) -> ClipTransform {
        var t = self
        t.zoom = zoom?.retimed(timing)
        t.xMove = xMove?.retimed(timing)
        t.yMove = yMove?.retimed(timing)
        t.keyframes = keyframes?.retimed(timing)
        return t
    }

    /// Stored properties that `retimed` passes through the timing, and those that aren't set at moments. The self-test
    /// fails when a property is in neither, so a new one has to be placed in one or the other.
    static let timedFields: Set<String> = ["zoom", "xMove", "yMove", "keyframes"]
    static let untimedFields: Set<String> = ["scale", "x", "y", "rotation"]
}

extension Clip {
    /// Changes the clip's length and moves everything set at moments in it to follow `timing`.
    mutating func apply(_ timing: ClipTiming) {
        duration = timing.length
        clampFades()
        transform = transform?.retimed(timing)
    }

    /// Plays the same stretch of a file `length` long the other way (or forwards again); what's set at moments in the
    /// clip stays on its picture.
    mutating func setReversed(_ backwards: Bool, fileLength length: Double) {
        let before = self
        sourceStart = max(0, length - (before.sourceStart + before.sourceLength))
        ramp = before.ramp?.mirrored(length: length)
        reversed = backwards ? true : nil
        apply(.reversed(length: duration))
    }

    /// Stored properties `apply` passes through the timing, and those that aren't set at moments in the clip (placement,
    /// footage, looks, or held to the clip's ends). The self-test fails when a property is in neither.
    static let timedFields: Set<String> = ["transform"]
    static let untimedFields: Set<String> = [
        "id", "trackID", "kind", "assetID", "start", "duration", "sourceStart", "speed", "fadeIn", "fadeOut",
        "fadeInCurve", "fadeOutCurve", "gainDB", "linkID", "color", "text", "grade", "transitionIn", "freeze",
        "reversedFrom", "reversed", "ramp", "captioned", "mask", "greenScreen", "dropShadow", "hueSaturation", "levels",
        "backgroundFill", "blur", "voiceIsolation",
    ]
}
