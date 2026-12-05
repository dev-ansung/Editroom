import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: parameter specs.
extension SelfTest {
    /// Tool schemas carry the catalog's ranges, and a value past the range is clamped to it.
    @MainActor static func paramSpecCheck() async -> Bool {
        let table: [(String, String, ParamSpec)] = [
            ("set_audio", "gain_db", .gainDB), ("set_track", "gain_db", .gainDB), ("set_speed", "speed", .speed),
            ("set_speed_ramp", "around", .speed), ("set_grade", "exposure", .exposure), ("set_grade", "temperature", .temperature),
            ("set_grade", "look_intensity", .lookIntensity), ("set_transform", "scale", .scale), ("set_transform", "rotation", .rotation),
            ("set_transform", "x", .offset), ("set_title_style", "size", .titleSize), ("set_title_style", "shadow_opacity", .titleShadowOpacity),
            ("set_captions", "position", .captionPosition),
        ]
        let drifted = table.filter { tool, arg, spec in
            let schema = MCPTools.registry[tool]?.definition["inputSchema"] as? [String: Any]
            let prop = (schema?["properties"] as? [String: Any])?[arg] as? [String: Any]
            return prop?["minimum"] as? Double != spec.range.lowerBound || prop?["maximum"] as? Double != spec.range.upperBound
                || (prop?["description"] as? String)?.hasSuffix("Range \(spec.rangeText).") != true
        }.map { "\($0.0).\($0.1)" }
        let sliders = [ParamSpec.speed, .rotation].allSatisfy { s in s.slider.map { s.range.contains($0.lowerBound) && s.range.contains($0.upperBound) } ?? false }
            && ParamSpec.scale.sliderRange == 5...1000 && ParamSpec.speed.sliderRange == 10...5000
        let m = EditorModel()
        var proj = Project()
        let photo = Clip(trackID: proj.videoTracks[0].id, kind: .image, assetID: UUID(), start: 0, duration: 3)
        proj.clips = [photo]
        m.load(proj, url: nil)
        _ = try? await MCPTools.call("set_transform", ["clip_id": photo.id.uuidString, "rotation": 900, "scale": 0.001], model: m, client: nil, draft: nil)
        let tf = m.project.clips.first?.transform
        let clamped = tf?.rotation == ParamSpec.rotation.range.upperBound && tf?.scale == ParamSpec.scale.range.lowerBound
        let good = drifted.isEmpty && sliders && clamped
        log("PARAM SPECS \(good ? "OK" : "FAIL") schemas=\(drifted.isEmpty) sliders=\(sliders) clamped=\(clamped)" +
            " (drifted \(drifted); rotation \(tf?.rotation ?? .nan) scale \(tf?.scale ?? .nan))")
        return good
    }
}
