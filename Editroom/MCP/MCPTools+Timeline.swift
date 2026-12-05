import AppKit
import Foundation

/// Putting clips on the timeline and cutting, moving and timing them.
extension MCPTools {
    static let timelineTools: [any MCPToolBody.Type] = [AddClip.self, AddTitle.self, AddSolid.self, MoveClip.self, TrimClip.self, SplitClip.self, DeleteClips.self, DuplicateClip.self, DetachAudio.self, FreezeFrame.self, ReverseClip.self, SetSpeed.self, SetSpeedRamp.self, SetMarker.self, DeleteMarkers.self, SetInOut.self, SetCaptions.self]

    struct AddClip: MCPToolBody {
        static let definition = tool("add_clip", "Add clip", "Drags a library item onto the timeline. A video with sound brings its audio, linked.",
             ["asset_id": str("A library item's id."), "start": num("Where on the timeline (default: the end of the track)."),
              "track": str("V1, V2… for video and photos; A1, A2… for audio (default V1 or A1)."),
              "source_start": num("Where in the file to start (default 0)."), "duration": num("How long (default: the rest of the file; 5 for a photo).")],
             required: ["asset_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let asset = try assetArg(args, p)
            let audioOnly = asset.kind == .audio
            let track = try trackArg(args["track"] as? String ?? (audioOnly ? "A1" : "V1"), p, kind: audioOnly ? .audio : .video)
            let start = max(0, (args["start"] as? Double) ?? (p.clips.filter { $0.trackID == track }.map(\.end).max() ?? 0))
            let source = max(0, (args["source_start"] as? Double) ?? 0)
            guard asset.kind == .image || source < asset.duration - 0.05 else { throw MCPToolError("source_start is past the end of \(asset.name) (\(round3(asset.duration))s).") }
            let rest = asset.kind == .image ? 5 : asset.duration - source
            let length = max(1 / p.fps, min((args["duration"] as? Double) ?? rest, asset.kind == .image ? 3600 : rest))
            let audioTrack = audioOnly ? track : (p.freeTrack(.audio, start: start, duration: length) ?? p.audioTracks.first?.id ?? TrackToken.newAudio)
            var clips = model.makeClips(.asset(asset.id), at: p.snapFrame(start), videoTrack: audioOnly ? (p.videoTracks.first?.id ?? track) : track,
                                        audioTrack: audioTrack)
            for i in clips.indices {
                clips[i].sourceStart = asset.kind == .image ? 0 : source
                clips[i].duration = p.snapFrame(length)
            }
            guard !clips.isEmpty else { throw MCPToolError("Couldn't make a clip from \(asset.name).") }
            try await perform([.place(clips, asset: asset.id)], model, who, draft)
            return json(["added": clips.map { ["id": $0.id.uuidString, "track": trackName($0.trackID, now()), "start": round3($0.start), "end": round3($0.end)] }])
        }
    }

    struct AddTitle: MCPToolBody {
        static let definition = tool("add_title", "Add title", "Adds a text title, typed in.", ["text": str("The words."), "start": num("Default 0."), "duration": num("Default 3."), "track": str("A video track (default: one that's free there, above V1).")], required: ["text"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let words = (args["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { throw MCPToolError("The title needs some text.") }
            let start = max(0, (args["start"] as? Double) ?? 0)
            let length = max(0.2, (args["duration"] as? Double) ?? 3)
            let track: UUID
            var edits: [MagicEdit] = []
            if let name = args["track"] as? String {
                track = try trackArg(name, p, kind: .video)
            } else {
                // Above the picture: the first video track (not V1) that's free there.
                let free = p.videoTracks.dropFirst().first { t in !p.clips.contains { $0.trackID == t.id && $0.start < start + length && $0.end > start } }
                if let t = free?.id {
                    track = t
                } else if draft != nil {
                    // None free: a new one on top, in the same step as the title.
                    track = UUID()
                    edits.append(addTrackEdit(.video, id: track))
                } else {
                    model.addTrack(.video)
                    track = model.project.videoTracks.last!.id
                }
            }
            var clip = Clip(trackID: track, kind: .text, start: p.snapFrame(start), duration: p.snapFrame(length))
            clip.text.string = ""
            edits += [.place([clip], asset: nil), .type(clip.id, words)]
            try await perform(edits, model, who, draft)
            return json(["added": ["id": clip.id.uuidString, "track": trackName(track, now()), "start": round3(clip.start), "end": round3(clip.end)]])
        }
    }

    struct AddSolid: MCPToolBody {
        static let definition = tool("add_solid", "Add solid", "Adds a solid color (a background, a flash, a color card).",
             ["color": str("Hex, like #000000 (default black)."), "start": num("Default 0."), "duration": num("Default 3."), "track": str("A video track (default: one that's free there).")])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let color = try colorArg(args["color"]) ?? .black
            let start = p.snapFrame(max(0, double(args["start"]) ?? 0))
            let length = p.snapFrame(max(1 / p.fps, double(args["duration"]) ?? 3))
            var edits: [MagicEdit] = []
            let track: UUID
            if let tn = args["track"] as? String {
                track = try trackArg(tn, p, kind: .video)
            } else if let free = p.videoTracks.first(where: { t in !t.locked && !p.clips.contains { $0.trackID == t.id && $0.start < start + length && $0.end > start } }) {
                track = free.id
            } else {
                track = UUID()
                edits.append(addTrackEdit(.video, id: track))
            }
            var solid = Clip(trackID: track, kind: .solid, start: start, duration: length)
            solid.color = color
            edits.append(.place([solid], asset: nil))
            try await perform(edits, model, who, draft)
            return json(clipsJSON([solid.id], now()))
        }
    }

    struct MoveClip: MCPToolBody {
        static let definition = tool("move_clip", "Move clip", "Moves a clip (and anything linked to it) in time, and optionally to another track of the same kind.", ["clip_id": str("A clip's id."), "start": num("New start."), "track": str("Optional new track.")], required: ["clip_id", "start"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            let start = max(0, try numArg(args, "start"))
            var tracks: [UUID: UUID] = [:]
            if let name = args["track"] as? String {
                tracks[c.id] = try trackArg(name, p, kind: c.kind.trackKind)
            }
            let ids = Array(p.unlocked(p.linked([c.id])))
            try await perform([.move(ids, from: c.start, to: p.snapFrame(start), tracks: tracks)], model, who, draft)
            return json(clipsJSON(ids, now()))
        }
    }

    struct TrimClip: MCPToolBody {
        static let definition = tool("trim_clip", "Trim clip", "Moves a clip's start and/or end edge on the timeline (and its linked clip's). The source moves with the start edge.", ["clip_id": str("A clip's id."), "start": num("New start edge."), "end": num("New end edge.")], required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            let ids = Array(p.unlocked(p.linked([c.id])))
            var edits: [MagicEdit] = []
            var newStart = c.start, newEnd = c.end
            if let s = args["start"] as? Double {
                // Not before the start of the file.
                let earliest = c.playsSource ? c.start - c.timelineSpan(from: 0, to: c.sourceStart) : 0
                newStart = p.snapFrame(max(max(0, earliest), s))
            }
            if let e = args["end"] as? Double {
                var latest = Double.infinity
                if c.playsSource, let limit = p.sourceLimit(c) { latest = c.start + c.timelineSpan(from: c.sourceStart, to: limit) }
                newEnd = p.snapFrame(min(latest, e))
            }
            guard newEnd - newStart >= 1 / p.fps else { throw MCPToolError("That would leave the clip with no length.") }
            if newStart != c.start { edits.append(.trimHead(ids, from: c.start, to: newStart)) }
            if newEnd != c.end { edits.append(.trimTail(ids, from: c.end, to: newEnd)) }
            guard !edits.isEmpty else { return json(clipsJSON(ids, p)) }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(ids, now()))
        }
    }

    struct SplitClip: MCPToolBody {
        static let definition = tool("split_clip", "Split clip", "Cuts a clip (and its linked clip) in two with the blade. Returns the new right-hand pieces.", ["clip_id": str("A clip's id."), "at": num("Timeline time inside the clip.")], required: ["clip_id", "at"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            let at = p.snapFrame(try numArg(args, "at"))
            guard at > c.start + 0.5 / p.fps, at < c.end - 0.5 / p.fps else { throw MCPToolError("\(round3(at))s isn't inside the clip (\(round3(c.start))–\(round3(c.end))).") }
            let ids = Array(p.unlocked(p.linked([c.id])))
            var pieces: [UUID: UUID] = [:]
            for id in ids { pieces[id] = UUID() }
            try await perform([.blade(ids, at: at, pieces: pieces, link: UUID())], model, who, draft)
            return json(["left": clipsJSON(ids, now()), "right": clipsJSON(ids.compactMap { pieces[$0] }, now())])
        }
    }

    struct DeleteClips: MCPToolBody {
        static let definition = tool("delete_clips", "Delete clips", "Deletes clips and anything linked to them.", ["clip_ids": ["type": "array", "items": ["type": "string"]], "ripple": ["type": "boolean", "description": "Close the gap left behind (default false)."]], required: ["clip_ids"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let raw = args["clip_ids"] as? [String] ?? []
            let ids = try raw.map { s -> UUID in
                guard let id = UUID(uuidString: s), p.clip(id) != nil else { throw MCPToolError("No clip with id \(s).") }
                return id
            }
            let all = Array(p.unlocked(p.linked(Set(ids))))
            guard !all.isEmpty else { throw MCPToolError("Nothing to delete (locked tracks?).") }
            try await perform([.remove(all, ripple: args["ripple"] as? Bool ?? false)], model, who, draft)
            return text("Deleted \(all.count) clip\(all.count == 1 ? "" : "s").")
        }
    }

    struct DuplicateClip: MCPToolBody {
        static let definition = tool("duplicate_clip", "Duplicate clip", "Copies a clip (and anything linked to it) to another time.",
             ["clip_id": str("A clip's id."), "start": num("Where the copy starts (default: straight after the clip).")], required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            let group = p.clips.filter { p.linked([c.id]).contains($0.id) }
            let t0 = group.map(\.start).min() ?? c.start
            let at = p.snapFrame(max(0, double(args["start"]) ?? (group.map(\.end).max() ?? c.end)))
            var links: [UUID: UUID] = [:]
            let copies = group.map { original -> Clip in
                var n = original
                n.id = UUID()
                if let l = n.linkID { if links[l] == nil { links[l] = UUID() }; n.linkID = links[l] }
                n.start = at + (original.start - t0)
                return n
            }
            try await perform([.place(copies, asset: c.assetID)], model, who, draft)
            return json(clipsJSON(copies.map(\.id), now()))
        }
    }

    struct DetachAudio: MCPToolBody {
        static let definition = tool("detach_audio", "Detach audio", "Unlinks a video from its sound, so each can be moved, trimmed or deleted on its own.", ["clip_id": str("The video's or its sound's id.")], required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            guard c.linkID != nil else { throw MCPToolError("That clip isn't linked to anything.") }
            let group = p.linked([c.id])
            try await perform([.change(c.id, "Detach") { q in q.unlink(ids: group) }], model, who, draft)
            return json(clipsJSON(Array(group), now()))
        }
    }

    struct FreezeFrame: MCPToolBody {
        static let definition = tool("freeze_frame", "Freeze frame", "Holds one frame of a video clip: the clip is cut there, the held frame goes in, and what follows on its tracks moves along to make room.",
             ["clip_id": str("A video clip's id."), "at": num("Timeline time inside the clip (default: its middle)."), "seconds": num("How long to hold (default 2).")],
             required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            guard c.kind == .video, !c.isFreeze else { throw MCPToolError("Freeze frames are made from a video clip.") }
            let t = p.snapFrame(double(args["at"]) ?? (c.start + c.duration / 2))
            guard t > c.start, t < c.end else { throw MCPToolError("at has to be inside the clip (\(round3(c.start))…\(round3(c.end))).") }
            let hold = max(1 / p.fps, double(args["seconds"]) ?? 2)
            let made = UUID()
            try await perform([.change(c.id, "Freeze") { q in q.insertFreeze(of: c, at: t, hold: hold, id: made) }], model, who, draft)
            return json(clipsJSON([made], now()))
        }
    }

    struct ReverseClip: MCPToolBody {
        static let definition = tool("reverse_clip", "Reverse", "Plays a clip (and its linked sound) backwards; again plays it forwards.", ["clip_id": str("A clip's id.")], required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            guard c.playsSource, c.reversedFrom == nil else { throw MCPToolError("Only video and sound from a file can be reversed.") }
            let group = p.unlocked(p.linked([c.id]))
            let backwards = !c.playsBackwards
            for m in p.clips where group.contains(m.id) && m.kind == .audio && backwards {
                if let id = m.assetID { model.media.prepareReversedAudio(id) }
            }
            try await perform([.change(c.id, backwards ? "Reverse" : "Forwards") { q in q.setReversed(group, backwards: backwards) }], model, who, draft)
            return json(clipsJSON(Array(group), now()))
        }
    }

    struct SetSpeed: MCPToolBody {
        static let definition = tool("set_speed", "Set speed", "Speeds a clip (and its linked sound) up or slows it down, keeping the same part of the file: 4 plays four times as fast and a quarter as long (a timelapse), 0.5 is slow motion. Clips after it on the track move to stay butted up.",
             ["clip_id": str("A clip's id."), "speed": ParamSpec.speed.schema("1 is normal.")], required: ["clip_id", "speed"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            guard c.playsSource else { throw MCPToolError("Only video and sound clips have a speed.") }
            let speed = ParamSpec.speed.clamp(try numArg(args, "speed"))
            let ids = p.unlocked(p.linked([c.id]))
            let label = speed >= 1 ? String(format: "Speed ×%g", speed) : String(format: "Slow ×%g", speed)
            try await perform([.change(c.id, label) { proj in proj.setSpeed(ids: ids, speed: speed) }], model, who, draft)
            return json(clipsJSON(Array(ids), now()))
        }
    }

    struct SetSpeedRamp: MCPToolBody {
        static let definition = tool("set_speed_ramp", "Set speed ramp", "A speed ramp on a clip (and its linked sound): it plays at `around` speed, eases into `speed` for the part of the file from `from` to `to`, then eases back. For a slow-motion moment (speed 0.25, around 1), fast-normal-fast B-roll (speed 1, around 4), or ramping into a cut (`to` left out, `speed` 4: it eases up toward the clip's end). Times are seconds in the file, like source_start. The clip's length changes; clips after it on the track move to stay butted up. remove: true takes a clip's ramp away.",
             ["clip_id": str("A clip's id."), "speed": ParamSpec.speed.schema("The speed from `from` to `to` (1 is normal)."),
              "from": num("Seconds in the file where it reaches `speed` (default: the clip's start, so no ease in)."),
              "to": num("Seconds in the file where it starts easing back (default: the clip's end, so no ease out)."),
              "ease": num("Seconds of the file each ease takes (default 0.4)."),
              "around": ParamSpec.speed.schema("The speed before and after (default 1)."),
              "remove": ["type": "boolean", "description": "Take the clip's ramp away (its speed stays)."]],
             required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            guard c.playsSource else { throw MCPToolError("Only video and sound clips have a speed.") }
            let ids = p.unlocked(p.linked([c.id]))
            func number(_ k: String) -> Double? { (args[k] as? Double) ?? (args[k] as? Int).map(Double.init) }
            if args["remove"] as? Bool == true {
                try await perform([.change(c.id, "No ramp") { proj in proj.retime(ids: ids) { $0.ramp = nil } }], model, who, draft)
                return json(clipsJSON(Array(ids), now()))
            }
            guard let speed = number("speed").map(ParamSpec.speed.clamp) else { throw MCPToolError("speed is needed (or remove: true).") }
            let s0 = c.sourceStart, L = max(1e-6, c.sourceLength), s1 = s0 + L
            let ease = max(0.04, number("ease") ?? 0.4)
            let around = ParamSpec.speed.clamp(number("around") ?? 1)
            let from = number("from").map { min(max($0, s0), s1) }
            let to = number("to").map { min(max($0, from ?? s0), s1) }
            guard from != nil || to != nil else { throw MCPToolError("Give from and/or to (seconds in the file); for one speed throughout, use set_speed.") }
            let f = { (s: Double) in min(1, max(0, (s - s0) / L)) }
            var points = (0.0, 0.0, 1.0, 1.0)
            if let from, from > s0 + 1e-3 { points.0 = f(from - ease); points.1 = f(from) }
            if let to, to < s1 - 1e-3 { points.2 = f(to); points.3 = f(to + ease) }
            if points.1 - points.0 < 0.001, points.3 - points.2 < 0.001 { throw MCPToolError("That ramp would sit outside the clip: from and to should be inside its part of the file (\(String(format: "%.2f", s0))–\(String(format: "%.2f", s1))s).") }
            let label = speed < around ? "Slow-mo ramp" : "Speed ramp"
            try await perform([.change(c.id, label) { proj in
                proj.setRamp(ids: ids, speed: speed, points: points, start: around, end: around)
            }], model, who, draft)
            return json(clipsJSON(Array(ids), now()))
        }
    }

    struct SetMarker: MCPToolBody {
        static let definition = tool("set_marker", "Set marker", "Adds a marker on the timeline, or changes one (give marker_id, from get_project). Use markers when asked to mark moments (beats, highlights, places to cut).",
             ["marker_id": str("To change an existing marker."), "time": num("Timeline seconds (needed for a new marker)."), "name": str("What to call it."),
              "color": ["type": "string", "enum": Marker.Tint.allCases.map(\.rawValue)]])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let tint = try (args["color"] as? String).map { c -> Marker.Tint in
                guard let t = Marker.Tint(rawValue: c) else { throw MCPToolError("color is " + Marker.Tint.allCases.map(\.rawValue).joined(separator: ", ") + ".") }
                return t
            }
            let time = double(args["time"]).map { p.snapFrame(max(0, $0)) }
            let label = args["name"] as? String
            var id = UUID()
            if let s = args["marker_id"] as? String {
                guard let m = p.markerList.first(where: { $0.id.uuidString == s.uppercased() }) else { throw MCPToolError("No marker \(s); get_project lists them.") }
                id = m.id
                try await perform([.change(nil, "Marker") { q in
                    guard let i = q.markers?.firstIndex(where: { $0.id == m.id }) else { return }
                    if let time { q.markers![i].time = time }
                    if let label { q.markers![i].name = label }
                    if let tint { q.markers![i].tint = tint }
                }], model, who, draft)
            } else {
                guard let time else { throw MCPToolError("time is needed for a new marker.") }
                let m = Marker(id: id, time: time, name: label ?? "Marker \((p.markers?.count ?? 0) + 1)", tint: tint ?? .yellow)
                try await perform([.change(nil, "Marker") { q in q.markers = (q.markers ?? []) + [m] }], model, who, draft)
            }
            guard let m = now().markerList.first(where: { $0.id == id }) else { throw MCPToolError("The marker didn't stick.") }
            return json(["id": m.id.uuidString, "time": round3(m.time), "name": m.name, "color": m.tint.rawValue])
        }
    }

    struct DeleteMarkers: MCPToolBody {
        static let definition = tool("delete_markers", "Delete markers", "Removes markers.", ["marker_ids": ["type": "array", "items": ["type": "string"]], "all": ["type": "boolean", "description": "Remove every marker."]])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let ids: Set<UUID> = args["all"] as? Bool == true ? Set(p.markerList.map(\.id))
                : Set(((args["marker_ids"] as? [String]) ?? []).compactMap { UUID(uuidString: $0) })
            guard !ids.isEmpty else { throw MCPToolError("Give marker_ids, or all: true.") }
            try await perform([.change(nil, "Markers") { q in
                q.markers?.removeAll { ids.contains($0.id) }
                if q.markers?.isEmpty == true { q.markers = nil }
            }], model, who, draft)
            return text("\(now().markerList.count) marker\(now().markerList.count == 1 ? "" : "s") left.")
        }
    }

    struct SetInOut: MCPToolBody {
        static let definition = tool("set_in_out", "Set in and out", "The in/out range: what Loop plays and what export can be limited to (range_only).",
             ["in": num("Timeline seconds."), "out": num("Timeline seconds."), "clear": ["type": "boolean", "description": "Remove the range."]])
        let call: Call

        func run() async throws -> [[String: Any]] {
            if args["clear"] as? Bool == true {
                try await perform([.change(nil, "Clear in/out") { q in q.inPoint = nil; q.outPoint = nil }], model, who, draft)
                return text("No in/out range.")
            }
            let i = double(args["in"]).map { p.snapFrame(max(0, $0)) }
            let o = double(args["out"]).map { p.snapFrame(max(0, $0)) }
            guard i != nil || o != nil else { throw MCPToolError("Give in and/or out, or clear: true.") }
            if let i, let o, o <= i { throw MCPToolError("out has to be after in.") }
            try await perform([.change(nil, "In/out") { q in
                if let i { q.inPoint = i; if let out = q.outPoint, out <= i { q.outPoint = nil } }
                if let o { q.outPoint = o; if let inn = q.inPoint, inn >= o { q.inPoint = nil } }
            }], model, who, draft)
            let r = now().playRange
            return json(["in": r.map { round3($0.start) } ?? NSNull(), "out": r.map { round3($0.end) } ?? NSNull()])
        }
    }

    struct SetCaptions: MCPToolBody {
        static let definition = tool("set_captions", "Set captions", "Captions from what's said: a caption track above the video shows the words of each captioned clip in short phrases, timed to the speech, and follows every trim and move of those clips. Give clip_ids to caption those clips' speech (a video's sound is its linked audio clip); with none, every clip of people talking is captioned (sound from video files and voiceover tracks, not music). Also sets the captions' style, and with edit fixes captions: a misheard word, a name spelled right, or a caption taken out. remove: true takes captions off clip_ids, or removes the caption track with none. Returns the captions.",
             ["clip_ids": ["type": "array", "items": ["type": "string"], "description": "Clips whose speech to caption (or un-caption with remove)."],
              "remove": ["type": "boolean", "description": "Take captions off instead."],
              "size": ParamSpec.captionSize.schema("Text size (default 64)."),
              "position": ParamSpec.captionPosition.schema("Where they sit, as a fraction of the frame from the top (default 0.78)."),
              "highlight": ["type": "boolean", "description": "Light up each word as it's said (default true)."],
              "hidden": ["type": "boolean", "description": "Hide or show the caption track (hidden captions aren't exported)."],
              "edit": ["type": "array", "description": "Captions to change, each found by a timeline time inside it (as set_captions or get_project return them): the words it should say, or \"\" to take it out. The caption keeps its time.",
                       "items": ["type": "object", "properties": ["at": ["type": "number", "description": "Timeline seconds inside the caption."],
                                                                 "text": ["type": "string", "description": "What it should say."]],
                                 "required": ["at", "text"]]]])
        let call: Call

        func run() async throws -> [[String: Any]] {
            func number(_ k: String) -> Double? { (args[k] as? Double) ?? (args[k] as? Int).map(Double.init) }
            let given = Set((args["clip_ids"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
            if !(args["clip_ids"] as? [String] ?? []).isEmpty, given.isEmpty { throw MCPToolError("clip_ids aren't clip ids from get_project.") }
            if args["remove"] as? Bool == true {
                let targets = p.captionTargets(given)
                try await perform([.change(targets.first, given.isEmpty ? "No captions" : "Remove captions") { proj in
                    if given.isEmpty { proj.removeCaptionTrack() } else { proj.removeCaptions(targets) }
                }], model, who, draft)
                return json(["captions": captionsJSON(draft?.project ?? model.project, model)])
            }
            guard Transcripts.available else { throw MCPToolError("Captions need speech recognition, which needs macOS 26 on this Mac.") }
            let targets = p.unlocked(given.isEmpty ? (p.captions == nil ? p.defaultCaptionTargets : []) : p.captionTargets(given))
            if !given.isEmpty, targets.isEmpty { throw MCPToolError("Those clips have no sound to caption.") }
            if p.captions == nil, targets.isEmpty { throw MCPToolError("There's no one talking to caption: give clip_ids of clips with speech.") }
            if args["edit"] != nil, p.captions == nil, targets.isEmpty { throw MCPToolError("There are no captions to edit.") }
            // What's said in them, heard first, so the captions are there when this returns.
            for c in p.clips where targets.contains(c.id) {
                if let id = c.assetID, let url = model.media.soundURL(id) { _ = await Transcripts.shared.ready(url) }
            }
            // Captions to fix, found on the captions as they'll be once these clips are captioned.
            var after = p
            after.addCaptions(targets)
            let shown = CaptionLayout.blocks(after) { model.media.transcript($0.id) }
            var fixes: [(CaptionBlock, String)] = []
            for e in args["edit"] as? [[String: Any]] ?? [] {
                guard let at = (e["at"] as? Double) ?? (e["at"] as? Int).map(Double.init), let text = e["text"] as? String else {
                    throw MCPToolError("Each edit needs at (timeline seconds) and text.")
                }
                let near = shown.first { at >= $0.start && at < $0.end }
                    ?? shown.min { abs(($0.start + $0.end) / 2 - at) < abs(($1.start + $1.end) / 2 - at) }.flatMap { b in
                        at >= b.start - 0.5 && at < b.end + 0.5 ? b : nil
                    }
                guard let b = near else { throw MCPToolError("No caption at \(String(format: "%.2f", at))s.") }
                fixes.append((b, text))
            }
            let size = number("size").map { $0.clamped(to: ParamSpec.captionSize.range) }
            let position = number("position").map { ParamSpec.captionPosition.clamp($0) }
            let highlight = args["highlight"] as? Bool, hidden = args["hidden"] as? Bool
            try await perform([.change(targets.first, "Captions") { proj in
                proj.addCaptions(targets)
                if let size { proj.captions?.style.size = size }
                if let position { proj.captions?.style.y = position }
                if let highlight { proj.captions?.style.highlight = highlight }
                if let hidden { proj.captions?.hidden = hidden }
                for (b, text) in fixes { proj.setCaptionText(b, to: text) }
            }], model, who, draft)
            return json(["captions": captionsJSON(draft?.project ?? model.project, model)])
        }
    }
}
