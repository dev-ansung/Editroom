import AppKit
import Foundation

struct MCPToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The tools agents get. Reading is instant; every change to the cut is played by the agent's own
/// cursor (dragging from the library, trimming edges, working the grade panel) and is one undo step.
@MainActor
enum MCPTools {
    static let instructions = """
    Editroom is a video editor. Times are in seconds. Video tracks are V1, V2, … (V1 is the bottom; \
    higher tracks cover lower ones) and audio tracks are A1, A2, …. A video with sound is placed as a \
    linked pair: moving, trimming or deleting either moves both. Placing, moving or trimming a clip, \
    title or solid over another on the same track overwrites what's underneath, as on the timeline. Start with \
    get_project and list_media; analyze_media finds a clip's best moments or a song's beats; \
    look_at_media shows you a clip or photo, and get_frame shows you the cut; search_media finds shots by what they \
    show or what's said. After looking at a clip, save what you saw with note_media; list_media gives those notes \
    back next time, so trust a clip's notes and look again only for an exact frame. Each edit is shown to the person with your own cursor and can be undone with history. \
    auto_edit builds a whole cut on its own, and export delivers it to a file (vertical, square or portrait too, at a \
    loudness target).
    """

    static func failure(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    // MARK: Definitions

    static func tool(_ name: String, _ title: String, _ description: String, _ props: [String: Any] = [:],
                     required: [String] = [], readOnly: Bool = false) -> [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": props, "required": required] as [String: Any],
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": false, "openWorldHint": false],
        ]
    }

    /// What an export with a loudness target came out at, measured from the file.
    static func loudnessJSON(_ r: LoudnessMeter.Result, target: Double?) -> [String: Any] {
        var d: [String: Any] = ["loudness_lufs": NSDecimalNumber(string: String(format: "%.1f", r.lufs)),
                                "true_peak_dbtp": NSDecimalNumber(string: String(format: "%.1f", r.truePeakDB))]
        if let target, abs(r.lufs - target) > 1 {
            d["note"] = String(format: "The target was %.0f LUFS; the sound is too quiet or too short to reach it.", target)
        }
        return d
    }

    static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }

    // MARK: Performing

    /// Plays edits with the agent's cursor and waits until they're done; during a Magic edit, just
    /// makes them in the draft.
    static func perform(_ edits: [MagicEdit], _ model: EditorModel, _ who: String, _ draft: MCPDraft?) async throws {
        if let draft { return draft.apply(edits) }
        reveal(edits, model)
        let color = Self.color(for: who)
        let start = AgentPresence.shared.take(who)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                await MagicShow.perform(model: model, edits: edits, as: MagicShow.Performer(name: who, color: color, start: start) { _ in
                    cont.resume()
                })
            }
        }
        // What it worked on is left selected, as if its cursor had clicked it, so the Inspector shows it.
        let touched = Set(edits.flatMap(\.clipIDs)).filter { model.project.clip($0) != nil }
        if !touched.isEmpty { model.selection = touched }
    }

    /// Scrolls the timeline so what's being edited is in view.
    static func reveal(_ edits: [MagicEdit], _ model: EditorModel) {
        var times: [Double] = []
        for e in edits {
            switch e {
            case .place(let clips, _): times += clips.flatMap { [$0.start, $0.end] }
            case .move(_, let from, let to, _): times += [from, to]
            case .trimHead(_, let from, let to), .trimTail(_, let from, let to): times += [from, to]
            case .blade(_, let at, _, _): times.append(at)
            default: times += e.clipIDs.compactMap { model.project.clip($0) }.flatMap { [$0.start, $0.end] }
            }
        }
        guard let lo = times.min(), let hi = times.max() else { return }
        let v = model.view
        let first = Double(v.scrollX / v.pps), last = Double((v.scrollX + v.viewWidth) / v.pps)
        guard lo < first || hi > last else { return }
        if hi - lo > last - first {
            model.setView(pps: (v.viewWidth - 80) / CGFloat(max(1, hi - lo)), scrollX: CGFloat(lo) * ((v.viewWidth - 80) / CGFloat(max(1, hi - lo))) - 40)
        } else {
            model.setView(scrollX: CGFloat(lo) * v.pps - v.viewWidth * 0.2)
        }
    }

    /// Claude in its orange, OpenAI's agents in their green, anyone else in a colour of their own.
    static func color(for name: String) -> NSColor {
        switch name {
        case "Claude": return NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case "Codex", "ChatGPT": return NSColor(srgbRed: 0.06, green: 0.64, blue: 0.50, alpha: 1)
        default:
            var h: UInt64 = 1469598103934665603
            for b in name.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
            return NSColor(hue: CGFloat(h % 360) / 360, saturation: 0.65, brightness: 0.95, alpha: 1)
        }
    }

    // MARK: Arguments

    static func numArg(_ args: [String: Any], _ key: String) throws -> Double {
        if let d = args[key] as? Double { return d }
        if let i = args[key] as? Int { return Double(i) }
        throw MCPToolError("\(key) is needed, in seconds.")
    }

    static func assetArg(_ args: [String: Any], _ p: Project) throws -> MediaAsset {
        guard let s = args["asset_id"] as? String else { throw MCPToolError("asset_id is needed (see list_media).") }
        guard let a = p.assets.first(where: { $0.id.uuidString == s.uppercased() || $0.name == s }) else {
            throw MCPToolError("No library item with id \(s). list_media has them.")
        }
        return a
    }

    static func clipArg(_ args: [String: Any], _ p: Project) throws -> Clip {
        guard let s = args["clip_id"] as? String else { throw MCPToolError("clip_id is needed (see get_project).") }
        guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s). get_project has them.") }
        guard !p.isLocked(c.trackID) else { throw MCPToolError("That clip is on a locked track.") }
        return c
    }

    static func trackArg(_ name: String, _ p: Project, kind: TrackKind) throws -> UUID {
        let n = name.uppercased().trimmingCharacters(in: .whitespaces)
        let prefix = kind == .video ? "V" : "A"
        guard n.hasPrefix(prefix), let i = Int(n.dropFirst()), i >= 1 else {
            throw MCPToolError("\(name) isn't a \(kind == .video ? "video track (V1, V2…)" : "audio track (A1, A2…)").")
        }
        let tracks = p.tracks(kind)
        guard i <= tracks.count else { throw MCPToolError("There's no \(n); there are \(tracks.count). add_track adds one.") }
        guard !tracks[i - 1].locked else { throw MCPToolError("\(n) is locked.") }
        return tracks[i - 1].id
    }

    // MARK: JSON

    /// Three decimal places, written as such ("5.417", not "5.4169999999999998").
    static func round3(_ v: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.3f", v)) }

    static func trackName(_ id: UUID, _ p: Project) -> String {
        if let i = p.trackIndex(id, kind: .video) { return "V\(i + 1)" }
        if let i = p.trackIndex(id, kind: .audio) { return "A\(i + 1)" }
        return "?"
    }

    /// A transcript in file seconds: sentences, the pauses between talking (and before and after it), and
    /// words if asked for.
    static func transcriptJSON(_ t: Transcript, asset a: MediaAsset, words: Bool) -> [String: Any] {
        var d: [String: Any] = ["asset_id": a.id.uuidString, "name": a.name, "duration": round3(a.duration)]
        guard !t.isEmpty else {
            d["status"] = "no_speech"
            d["note"] = "Nobody talks in it (or only music or noise)."
            return d
        }
        d["status"] = "ready"
        d["language"] = t.language
        d["times"] = "Seconds in the file. A clip plays the file from its source_start."
        d["sentences"] = t.sentences().map { ["start": round3($0.start), "end": round3($0.end), "text": $0.text] }
        // Silence of half a second or more, which is where cuts can go (filler like "um" isn't written
        // out, so it shows as a pause).
        let talk = t.speech()
        var pauses: [[String: Any]] = []
        var at = 0.0
        for s in talk {
            if s.start - at >= 0.5 { pauses.append(["start": round3(at), "end": round3(s.start)]) }
            at = s.end
        }
        if a.duration - at >= 0.5 { pauses.append(["start": round3(at), "end": round3(a.duration)]) }
        d["pauses"] = pauses
        if words { d["words"] = t.words.map { [round3($0.start), round3($0.end), $0.text] as [Any] } }
        return d
    }

    static func assetJSON(_ a: MediaAsset) -> [String: Any] {
        var d: [String: Any] = ["id": a.id.uuidString, "name": a.name, "kind": a.kind.rawValue, "path": a.path]
        if a.kind != .image { d["duration"] = round3(a.duration) }
        if a.kind != .audio { d["width"] = a.width; d["height"] = a.height }
        if a.kind == .video { d["fps"] = round3(a.fps); d["has_audio"] = a.hasAudio }
        return d
    }

    /// A library item with whether people talk in it (once it's been heard), for list_media.
    @MainActor static func assetJSON(_ a: MediaAsset, media: MediaStore, common: Set<String> = []) -> [String: Any] {
        var d = assetJSON(a)
        if let s = media.sceneTags(a.id) {
            let shows = s.top(20).filter { !common.contains($0) }.prefix(8)
            if !shows.isEmpty { d["shows"] = Array(shows) }
        }
        if let n = MediaNotes.note(for: a.path) { d["notes"] = n.text }
        if let t = media.transcript(a.id) {
            d["speech"] = !t.isEmpty
            if !t.isEmpty { d["says"] = String(t.text.prefix(120)) + (t.text.count > 120 ? "…" : "") }
        }
        return d
    }

    static func clipsJSON(_ ids: [UUID], _ p: Project) -> [[String: Any]] {
        ids.compactMap { p.clip($0) }.map { clipJSON($0, p) }
    }

    static func clipJSON(_ c: Clip, _ p: Project) -> [String: Any] {
        var d: [String: Any] = ["id": c.id.uuidString, "name": p.name(of: c), "kind": c.kind.rawValue, "track": trackName(c.trackID, p),
                                "start": round3(c.start), "end": round3(c.end), "duration": round3(c.duration)]
        if c.kind.usesSource { d["source_start"] = round3(c.sourceStart); d["asset_id"] = c.assetID?.uuidString ?? "" }
        if c.speed != 1 { d["speed"] = c.speed }
        if c.isRamped, let r = c.ramp {
            // Speed ramp, in seconds of the file (as set_speed_ramp takes them): `speed` from `from` to `to`,
            // easing from `start_speed` before and to `end_speed` after.
            d["speed_ramp"] = ["from": r.inTo, "to": r.outFrom, "ease_in": r.inTo - r.inFrom, "ease_out": r.outTo - r.outFrom,
                               "start_speed": r.startSpeed, "end_speed": r.endSpeed]
        }
        if c.isReversed { d["reversed"] = true }
        if c.isFreeze { d["freeze_frame"] = true }
        if let link = c.linkID, let other = p.clips.first(where: { $0.linkID == link && $0.id != c.id }) { d["linked_to"] = other.id.uuidString }
        if c.kind == .audio || c.gainDB != 0 { d["gain_db"] = round3(c.gainDB) }
        if c.fadeIn > 0 { d["fade_in"] = round3(c.fadeIn) }
        if c.fadeOut > 0 { d["fade_out"] = round3(c.fadeOut) }
        if let t = c.transitionIn { d["transition_in"] = ["kind": t.kind.rawValue, "duration": t.duration] }
        if c.kind == .text {
            d["text"] = c.text.string
            d["style"] = ["font": c.text.fontName.isEmpty ? "System" : c.text.fontName, "size": round3(c.text.size), "bold": c.text.bold,
                          "letter_spacing": round3(c.text.letterSpacing ?? 0),
                          "animation_in": (c.text.animation?.entrance ?? .none).rawValue,
                          "animation_out": (c.text.animation?.exit ?? .none).rawValue,
                          "animation_in_duration": round3(c.text.animation?.inDuration ?? TitleAnimation().inDuration),
                          "animation_out_duration": round3(c.text.animation?.outDuration ?? TitleAnimation().outDuration),
                          "color": hex(c.text.color), "x": round3(c.text.x), "y": round3(c.text.y)]
        }
        if c.kind == .solid { d["color"] = hex(c.color) }
        if let tf = c.transform, !tf.isIdentity {
            var t: [String: Any] = ["scale": round3(tf.scale), "x": round3(tf.x), "y": round3(tf.y)]
            // An animated zoom: seconds into the clip that it moves in and out.
            if let z = tf.zoom {
                var zd: [String: Any] = ["mode": z.mode == .zoomIn ? "in" : z.mode == .zoomOut ? "out" : "in_out", "smooth": z.smooth]
                if let from = z.from { zd["from"] = round3(from) }
                if z.mode != .zoomOut { zd["in"] = [round3(z.p1), round3(z.p2)] }
                if z.mode != .zoomIn { zd["out"] = [round3(z.p3), round3(z.p4)] }
                t["zoom"] = zd
            }
            if let xm = tf.xMove {
                var xd: [String: Any] = ["mode": xm.mode == .zoomIn ? "in" : xm.mode == .zoomOut ? "out" : "in_out", "from": round3(xm.from), "smooth": xm.smooth]
                if xm.mode != .zoomOut { xd["in"] = [round3(xm.p1), round3(xm.p2)] }
                if xm.mode != .zoomIn { xd["out"] = [round3(xm.p3), round3(xm.p4)] }
                t["x_move"] = xd
            }
            if let ym = tf.yMove {
                var yd: [String: Any] = ["mode": ym.mode == .zoomIn ? "in" : ym.mode == .zoomOut ? "out" : "in_out", "from": round3(ym.from), "smooth": ym.smooth]
                if ym.mode != .zoomOut { yd["in"] = [round3(ym.p1), round3(ym.p2)] }
                if ym.mode != .zoomIn { yd["out"] = [round3(ym.p3), round3(ym.p4)] }
                t["y_move"] = yd
            }
            if let r = tf.rotation { t["rotation"] = round3(r) }
            if let keys = tf.keyframes {
                t["keyframes"] = keys.map { ["time": round3($0.time), "scale": round3($0.scale), "x": round3($0.x), "y": round3($0.y),
                                             "rotation": round3($0.rotation), "smooth": $0.smooth] as [String: Any] }
            }
            d["transform"] = t
        }
        // Added effects (an "on": false one is kept but not drawn).
        if let m = c.mask {
            d["mask"] = ["on": m.on, "x": round3(m.x), "y": round3(m.y), "width": round3(m.width), "height": round3(m.height),
                         "feather": round3(m.feather), "corners": round3(m.corners),
                         "shadow": round3(m.shadow ?? 0)] as [String: Any]
        }
        if let hs = c.hueSaturation {
            var ranges: [String: Any] = [:]
            for (r, v) in hs.shifts where !v.isZero { ranges[r.rawValue] = ["hue": v.hue, "saturation": v.saturation, "lightness": v.lightness] }
            d["hue_saturation"] = ["on": hs.on, "ranges": ranges] as [String: Any]
        }
        if let lv = c.levels { d["levels"] = ["on": lv.on, "black": lv.black, "white": lv.white, "midtones": (lv.midPoint * 10).rounded() / 10] as [String: Any] }
        if let f = c.backgroundFill { d["background_fill"] = ["on": f.on, "blur": f.blur, "dim": f.dim] as [String: Any] }
        if let b = c.blur { d["blur"] = ["on": b.on, "amount": b.amount] as [String: Any] }
        if let e = c.voiceIsolation { d["voice_isolation"] = ["on": e.on, "amount": e.amount] as [String: Any] }
        if let k = c.greenScreen {
            d["green_screen"] = ["on": k.on, "screen": k.blue ? "blue" : "green", "threshold": round3(k.threshold), "feather": round3(k.feather)] as [String: Any]
        }
        if let s = c.dropShadow {
            d["drop_shadow"] = ["on": s.on, "color": hex(s.color), "opacity": round3(s.opacity), "blur": round3(s.blur), "distance": round3(s.distance)] as [String: Any]
        }
        if let g = c.grade {
            var gd: [String: Any] = [:]
            if let look = g.look { gd["look"] = g.lookLabel; if look != g.lookLabel { gd["look_file"] = look } }
            if g.lookIntensity != 1 { gd["look_intensity"] = g.lookIntensity }
            if g.off { gd["enabled"] = false }
            for (k, v) in [("exposure", g.exposure), ("contrast", g.contrast), ("saturation", g.saturation), ("temperature", g.temperature), ("tint", g.tint),
                           ("shadows_level", g.shadowsLevel), ("midtones_level", g.midtonesLevel), ("highlights_level", g.highlightsLevel)] where v != 0 {
                gd[k] = round3(v)
            }
            d["grade"] = gd
        }
        return d
    }

    /// A new empty track with a known id, so the same edit makes the same track when it's played back.
    static func addTrackEdit(_ kind: TrackKind, id: UUID) -> MagicEdit {
        .change(nil, kind == .video ? "Add video track" : "Add audio track") { proj in
            var t = Track(kind: kind)
            t.id = id
            if kind == .video { proj.videoTracks.append(t) } else { proj.audioTracks.append(t) }
        }
    }

    static func projectJSON(_ p: Project, title: String, playhead: Double) -> [String: Any] {
        let tracks = p.videoTracks.enumerated().reversed().map { i, t in
            ["name": "V\(i + 1)", "kind": "video", "hidden": t.hidden, "locked": t.locked] as [String: Any]
        } + p.audioTracks.enumerated().map { i, t in
            ["name": "A\(i + 1)", "kind": "audio", "muted": t.muted, "solo": t.solo, "locked": t.locked, "gain_db": t.gainDB] as [String: Any]
        }
        let clips = p.clips.sorted {
            (trackName($0.trackID, p), $0.start) < (trackName($1.trackID, p), $1.start)
        }.map { clipJSON($0, p) }
        return [
            "name": title,
            "sequence": ["width": p.width, "height": p.height, "fps": p.fps, "hdr": p.isHDR, "duration": round3(p.duration)],
            "playhead": round3(playhead),
            "capabilities": capabilities,
            "tracks": tracks,
            "clips": clips,
            "markers": p.markerList.map { ["id": $0.id.uuidString, "time": round3($0.time), "name": $0.name, "color": $0.tint.rawValue] },
            "in_out": p.playRange.map { ["in": round3($0.start), "out": round3($0.end)] } ?? NSNull(),
            "captions": p.captions.map { c in
                ["hidden": c.hidden, "size": c.style.size, "position": c.style.y, "highlight": c.style.highlight,
                 "clip_ids": p.captionedClips.map(\.id.uuidString)] as [String: Any]
            } ?? NSNull(),
        ]
    }

    /// The caption track and its captions, as set_captions returns them.
    @MainActor static func captionsJSON(_ p: Project, _ model: EditorModel) -> Any {
        guard let track = p.captions else { return NSNull() }
        let blocks = CaptionLayout.blocks(p) { model.media.transcript($0.id) }
        return ["hidden": track.hidden, "size": track.style.size, "position": track.style.y, "highlight": track.style.highlight,
                "clip_ids": p.captionedClips.map(\.id.uuidString),
                "count": blocks.count,
                "captions": blocks.prefix(60).map { ["start": round3($0.start), "end": round3($0.end), "text": $0.text] }] as [String: Any]
    }
}

extension MCPTools {
    static func hex(_ c: RGBA) -> String {
        String(format: "#%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }

    static func colorArg(_ v: Any?) throws -> RGBA? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces) else { return nil }
        let h = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard h.count == 6, let n = UInt32(h, radix: 16) else { throw MCPToolError("Colors are hex, like #FF4A1C.") }
        return RGBA(r: Double(n >> 16 & 255) / 255, g: Double(n >> 8 & 255) / 255, b: Double(n & 255) / 255, a: 1)
    }

    static func double(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) }
}
