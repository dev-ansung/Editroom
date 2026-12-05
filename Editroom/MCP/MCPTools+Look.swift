import AppKit
import Foundation

/// How clips look and sound: color, effects, framing, titles, fades and transitions.
extension MCPTools {
    static let lookTools: [any MCPToolBody.Type] = [ListLooks.self, SetGrade.self, SetAudio.self, SetTransition.self, SetEffects.self, SetTransform.self, SetTitleStyle.self, SetSolidColor.self]

    struct ListLooks: MCPToolBody {
        static let definition = tool("list_looks", "List looks", "The built-in looks for set_grade.", readOnly: true)
        let call: Call

        func run() async throws -> [[String: Any]] {
            return json(BuiltInLook.all.map(\.name))
        }
    }

    struct SetGrade: MCPToolBody {
        static let definition = tool("set_grade", "Color", "The Color effect (look, exposure, contrast, saturation, temperature, wheels) for video and photo clips; titles and solids have their own color. Leave out what shouldn't change.",
             ["clip_ids": ["type": "array", "items": ["type": "string"]], "clip_id": str("One clip's id, instead of clip_ids."),
              "look": str("A look from list_looks, a .cube file path, or \"none\"."),
              "look_intensity": ParamSpec.lookIntensity.schema("How strongly the look is applied."), "exposure": ParamSpec.exposure.schema("Stops."), "contrast": ParamSpec.contrast.schema("Contrast."), "saturation": ParamSpec.gradeSaturation.schema("Saturation."),
              "temperature": ParamSpec.temperature.schema("Negative is cooler."), "tint": ParamSpec.tint.schema("Positive is toward magenta."),
              "shadows_level": ParamSpec.toneLevel.schema("Brightness of the darks: lift (positive) or crush them, the rest barely moves."),
              "midtones_level": ParamSpec.toneLevel.schema("Brightness of the middle tones, like gamma."),
              "highlights_level": ParamSpec.toneLevel.schema("Brightness of the brights: pull them down (negative) or push them up."),
              "enabled": ["type": "boolean", "description": "false switches the grade off without losing it (not shown or exported); true switches it back on."]])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let raw = args["clip_ids"] as? [String] ?? (args["clip_id"] as? String).map { [$0] } ?? []
            var edits: [MagicEdit] = []
            for s in raw {
                guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s).") }
                guard c.kind != .audio else { throw MCPToolError("\(p.name(of: c)) is sound; it has no color.") }
                guard c.kind == .video || c.kind == .image else {
                    throw MCPToolError("\(p.name(of: c)) is a \(c.kind == .text ? "title: its color, outline and shadow are set with set_title_style" : "solid: its color is set with set_solid_color"), not graded.")
                }
                if let look = args["look"] as? String {
                    if look.lowercased() == "none" {
                        edits.append(.change(id, "No look") { proj in
                            if let i = proj.index(of: id) { var g = proj.clips[i].grade ?? ColorGrade(); g.look = nil; proj.clips[i].grade = g.isNeutral ? nil : g }
                        })
                    } else {
                        let path = (look as NSString).expandingTildeInPath
                        if BuiltInLook.named(look) == nil, path.lowercased().hasSuffix(".cube") {
                            guard FileManager.default.fileExists(atPath: path) else { throw MCPToolError("No file at \(path).") }
                            guard GradeBaker.cubeFile(path) != nil else {
                                throw MCPToolError("\((path as NSString).lastPathComponent) isn't a 3D .cube LUT Editroom can read (it needs a LUT_3D_SIZE line and that many³ rows of three numbers).")
                            }
                        }
                        guard BuiltInLook.named(look) != nil || (path.lowercased().hasSuffix(".cube") && GradeBaker.cubeFile(path) != nil) else {
                            throw MCPToolError("No look called \(look). list_looks has the built-in ones.")
                        }
                        edits.append(.look(id, name: BuiltInLook.named(look) != nil ? look : path))
                    }
                }
                for key in MagicGradeKey.allCases {
                    let field = key == .exposure ? "exposure" : key == .contrast ? "contrast" : "saturation"
                    if let v = args[field] as? Double { edits.append(.grade(id, key, to: v.clamped(to: key.range))) }
                }
                let intensity = args["look_intensity"] as? Double, temp = args["temperature"] as? Double, tint = args["tint"] as? Double
                let lows = args["shadows_level"] as? Double, mids = args["midtones_level"] as? Double, highs = args["highlights_level"] as? Double
                let enabled = args["enabled"] as? Bool
                if intensity != nil || temp != nil || tint != nil || lows != nil || mids != nil || highs != nil || enabled != nil {
                    edits.append(.change(id, "Color") { proj in
                        guard let i = proj.index(of: id) else { return }
                        var g = proj.clips[i].grade ?? ColorGrade()
                        if let intensity { g.lookIntensity = ParamSpec.lookIntensity.clamp(intensity) }
                        if let temp { g.temperature = ParamSpec.temperature.clamp(temp) }
                        if let tint { g.tint = ParamSpec.tint.clamp(tint) }
                        if let lows { g.shadowsLevel = ParamSpec.toneLevel.clamp(lows) }
                        if let mids { g.midtonesLevel = ParamSpec.toneLevel.clamp(mids) }
                        if let highs { g.highlightsLevel = ParamSpec.toneLevel.clamp(highs) }
                        if let enabled { g.off = !enabled }
                        proj.clips[i].grade = g.isNeutral ? nil : g
                    })
                }
            }
            guard !edits.isEmpty else { throw MCPToolError("Nothing to change: give clip_ids and at least one setting.") }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(raw.compactMap(UUID.init(uuidString:)), now()))
        }
    }

    struct SetAudio: MCPToolBody {
        static let definition = tool("set_audio", "Set level and fades", "A clip's sound level, and its fades: a sound clip's fade its sound, a video, photo, title or solid's fade its picture (in from black, out to black).", ["clip_id": str("A clip's id."), "gain_db": ParamSpec.gainDB.schema("Sound level in dB."), "fade_in": num("Seconds."), "fade_out": num("Seconds.")], required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            var edits: [MagicEdit] = []
            if let g = args["gain_db"] as? Double { edits.append(.gain(c.id, from: c.gainDB, to: ParamSpec.gainDB.clamp(g))) }
            if let f = args["fade_in"] as? Double { edits.append(.fadeIn(c.id, to: max(0, min(f, c.duration)))) }
            if let f = args["fade_out"] as? Double { edits.append(.fadeOut(c.id, to: max(0, min(f, c.duration)))) }
            guard !edits.isEmpty else { throw MCPToolError("Give gain_db, fade_in or fade_out.") }
            try await perform(edits, model, who, draft)
            return json(clipsJSON([c.id], now()))
        }
    }

    struct SetTransition: MCPToolBody {
        static let definition = tool("set_transition", "Set transition", "A transition into a clip from the clip that ends where it starts on the same track. Pictures on the tracks above that start or end at the same cut go through it too, unless they have a transition of their own.", ["clip_id": str("The later clip's id."), "kind": ["type": "string", "enum": ["dissolve", "dipToBlack", "wipe", "none"]], "duration": num("Seconds (default 0.5).")], required: ["clip_id", "kind"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            let kindName = args["kind"] as? String ?? "dissolve"
            if kindName == "none" {
                try await perform([.change(c.id, "No transition") { proj in if let i = proj.index(of: c.id) { proj.clips[i].transitionIn = nil } }], model, who, draft)
            } else {
                guard let kind = TransitionKind(rawValue: kindName) else { throw MCPToolError("kind is dissolve, dipToBlack, wipe or none.") }
                guard p.clips.contains(where: { $0.trackID == c.trackID && $0.id != c.id && abs($0.end - c.start) < 1e-3 }) else {
                    throw MCPToolError("Nothing ends where this clip starts on its track, so there's nothing to transition from.")
                }
                let t = Transition(kind: kind, duration: max(0.04, (args["duration"] as? Double) ?? 0.5))
                try await perform([.transition(c.id, t)], model, who, draft)
            }
            return json(clipsJSON([c.id], now()))
        }
    }

    struct SetEffects: MCPToolBody {
        static let definition = tool("set_effects", "Hue/saturation, levels, mask, green screen, background fill, blur and voice isolation",
             "Effects on a video, photo or solid, and Voice Isolation on sound. voice_isolation (a sound clip, or a video's linked sound): as Final Cut's, keeps the voice and takes out everything else (noise, room, music); amount (0...100, default 100: all of it out); it's made in the background the first time. hue_saturation (video and photos): Photoshop's Hue/Saturation, for all colors (range master) or one range of them. levels (video and photos): black and white points, 0...255. mask: a rectangle on the clip's picture (before set_transform moves and scales it, so it goes with it), corners 100 for fully round (a circle when square), a shadow under it; a rounded mask with a shadow plus a smaller scale makes a picture-in-picture. green_screen: takes the green (or blue) screen out of the picture, showing what's on the tracks below. background_fill (video and photos): fills the frame around a picture of another shape (a portrait clip in a wide frame, a wide photo in a vertical one) with a blurred, darkened copy of it that covers the frame, instead of black. blur (video and photos): a Gaussian blur on the picture. Give an object to add or change one (leave out what shouldn't change); {\"remove\": true} takes it off.",
             ["clip_id": str("A video, photo or solid clip's id."),
              "hue_saturation": ["type": "object", "description": "remove (true takes it off), on (boolean), range (master, reds, yellows, greens, cyans, blues or magentas; default master), hue (degrees, \(ParamSpec.hue.rangeText)), saturation (\(ParamSpec.hueSaturation.rangeText)), lightness (\(ParamSpec.lightness.rangeText)). Each range keeps its own values."],
              "background_fill": ["type": "object", "description": "remove (true takes it off), on (boolean), blur (\(ParamSpec.fillBlur.rangeText), default 40), dim (\(ParamSpec.fillDim.rangeText): how much darker the copy is, default 20)."],
              "blur": ["type": "object", "description": "remove (true takes it off), on (boolean), amount (\(ParamSpec.blurAmount.rangeText), default 20; 100 is a fifteenth of the frame's height)."],
              "levels": ["type": "object", "description": "remove (true takes it off), on (boolean), black (\(ParamSpec.levelsBlack.rangeText): this and darker becomes black), white (\(ParamSpec.levelsWhite.rangeText): this and brighter becomes white), midtones (on the same 0...255 scale, between black and white: halfway leaves the midtones, nearer black brightens them, nearer white darkens them; it keeps them in proportion if black or white move after). Give black and white first when changing them too."],
              "mask": ["type": "object", "description": "remove (true takes it off), on (boolean), x and y (its centre, 0...1 from the top left of the frame), width and height (0...1 of the frame), corners (\(ParamSpec.maskCorners.rangeText), 100 fully round), feather (soft edge, points for a 1080-pixel-tall frame, \(ParamSpec.maskFeather.rangeText)), shadow (\(ParamSpec.maskShadow.rangeText), a soft shadow under it; 0 none)."],
              "green_screen": ["type": "object", "description": "remove (true takes it off), on (boolean), screen (green or blue), threshold (\(ParamSpec.keyThreshold.rangeText), how much goes; default 40), feather (\(ParamSpec.keyFeather.rangeText), how soft the edge; default 10)."],
              "voice_isolation": ["type": "object", "description": "remove (true takes it off), on (boolean), amount (\(ParamSpec.voiceIsolation.rangeText): how much of everything but the voice is taken out; default 100)."]],
             required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            func removes(_ v: Any?) -> Bool { v as? Bool == false || (v as? [String: Any])?["remove"] as? Bool == true }
            // Voice Isolation goes on the sound: this clip if it's sound, else the sound linked to it.
            var enhanceEdits: [MagicEdit] = []
            if args["voice_isolation"] != nil {
                let sounds = c.kind == .audio ? [c] : p.clips.filter { $0.kind == .audio && $0.linkID != nil && $0.linkID == c.linkID }
                guard !sounds.isEmpty else { throw MCPToolError("\(p.name(of: c)) has no sound to enhance.") }
                for snd in sounds {
                    var e: VoiceIsolation? = snd.voiceIsolation
                    if removes(args["voice_isolation"]) { e = nil } else if let o = args["voice_isolation"] as? [String: Any] {
                        var v = e ?? VoiceIsolation()
                        v.on = o["on"] as? Bool ?? true
                        if let x = double(o["amount"]) { v.amount = ParamSpec.voiceIsolation.clamp(x) }
                        e = v
                    }
                    let value = e
                    enhanceEdits.append(.change(snd.id, "Voice Isolation") { q in if let i = q.index(of: snd.id) { q.clips[i].voiceIsolation = value } })
                }
            }
            if c.kind == .audio {
                guard !enhanceEdits.isEmpty else { throw MCPToolError("Sound takes voice_isolation; the other effects are for pictures.") }
                try await perform(enhanceEdits, model, who, draft)
                return json(clipsJSON([c.id], now()))
            }
            guard c.isTransformable else { throw MCPToolError(c.kind == .text ? "Titles have their own outline and shadow: set_title_style." : "Sound has no picture.") }
            var mask = c.mask, key = c.greenScreen, shadow = c.dropShadow
            if removes(args["mask"]) { mask = nil } else if let o = args["mask"] as? [String: Any] {
                var m = mask ?? ClipMask()
                m.on = o["on"] as? Bool ?? true
                if let v = double(o["x"]) { m.x = v.clamped(to: -1...2) }
                if let v = double(o["y"]) { m.y = v.clamped(to: -1...2) }
                if let v = double(o["width"]) { m.width = v.clamped(to: 0.02...2) }
                if let v = double(o["height"]) { m.height = v.clamped(to: 0.02...2) }
                if let v = double(o["feather"]) { m.feather = ParamSpec.maskFeather.clamp(v) }
                if let v = double(o["corners"]) { m.corners = ParamSpec.maskCorners.clamp(v) }
                if let v = double(o["shadow"]) { m.shadow = ParamSpec.maskShadow.clamp(v) }
                mask = m
            }
            if removes(args["green_screen"]) { key = nil } else if let o = args["green_screen"] as? [String: Any] {
                guard c.kind != .solid else { throw MCPToolError("A solid has no screen to take out.") }
                var k = key ?? ChromaKey()
                k.on = o["on"] as? Bool ?? true
                if let s = o["screen"] as? String { k.blue = s == "blue" }
                if let v = double(o["threshold"]) { k.threshold = ParamSpec.keyThreshold.clamp(v) }
                if let v = double(o["feather"]) { k.feather = ParamSpec.keyFeather.clamp(v) }
                key = k
            }
            var hueSat = c.hueSaturation, levels = c.levels
            let footage = c.kind == .video || c.kind == .image
            if removes(args["hue_saturation"]) { hueSat = nil } else if let o = args["hue_saturation"] as? [String: Any] {
                guard footage else { throw MCPToolError("Hue/Saturation is for video and photos.") }
                var v = hueSat ?? HueSaturation()
                v.on = o["on"] as? Bool ?? true
                let range = (o["range"] as? String).flatMap { HueSaturation.Range(rawValue: $0.lowercased()) } ?? .master
                var sh = v.shift(range)
                if let x = double(o["hue"]) { sh.hue = ParamSpec.hue.clamp(x) }
                if let x = double(o["saturation"]) { sh.saturation = ParamSpec.hueSaturation.clamp(x) }
                if let x = double(o["lightness"]) { sh.lightness = ParamSpec.lightness.clamp(x) }
                v.shifts[range] = sh.isZero ? nil : sh
                hueSat = v
            }
            if removes(args["levels"]) { levels = nil } else if let o = args["levels"] as? [String: Any] {
                guard footage else { throw MCPToolError("Levels is for video and photos.") }
                var v = levels ?? LevelsAdjust()
                v.on = o["on"] as? Bool ?? true
                if let x = double(o["black"]) { v.black = ParamSpec.levelsBlack.clamp(x) }
                if let x = double(o["white"]) { v.white = ParamSpec.levelsWhite.clamp(x) }
                if let x = double(o["midtones"]) { v.midtones = v.midtones(at: x) }
                if v.white <= v.black { v.white = min(255, v.black + 1) }
                levels = v
            }
            var fill = c.backgroundFill, blur = c.blur
            if removes(args["background_fill"]) { fill = nil } else if let o = args["background_fill"] as? [String: Any] {
                guard footage else { throw MCPToolError("Background fill is for video and photos.") }
                var v = fill ?? BackgroundFill()
                v.on = o["on"] as? Bool ?? true
                if let x = double(o["blur"]) { v.blur = ParamSpec.fillBlur.clamp(x) }
                if let x = double(o["dim"]) { v.dim = ParamSpec.fillDim.clamp(x) }
                fill = v
            }
            if removes(args["blur"]) { blur = nil } else if let o = args["blur"] as? [String: Any] {
                guard footage else { throw MCPToolError("Blur is for video and photos.") }
                var v = blur ?? ClipBlur()
                v.on = o["on"] as? Bool ?? true
                if let x = double(o["amount"]) { v.amount = ParamSpec.blurAmount.clamp(x) }
                blur = v
            }
            let (m, k, s, hs, lv, bf, bl) = (mask, key, shadow, hueSat, levels, fill, blur)
            try await perform([.change(c.id, "Effects") { q in
                guard let i = q.index(of: c.id) else { return }
                q.clips[i].mask = m
                q.clips[i].greenScreen = k
                q.clips[i].dropShadow = s
                q.clips[i].hueSaturation = hs
                q.clips[i].levels = lv
                q.clips[i].backgroundFill = bf
                q.clips[i].blur = bl
            }] + enhanceEdits, model, who, draft)
            return json(clipsJSON([c.id], now()))
        }
    }

    struct SetTransform: MCPToolBody {
        static let definition = tool("set_transform", "Position, scale, rotation and zoom", "Moves, scales and turns a video, photo or solid in the frame, for reframing (keeping a subject in a vertical crop, a picture-in-picture). With zoom, it animates over the clip between the full frame and this scale and framing: pushing in on a moment, or following the action in a screen recording. A title's place is set with set_title_style.",
             ["clip_id": str("A clip's id."), "scale": ParamSpec.scale.schema("1 fits the frame; 2 is twice as big. With zoom, how far in it goes (default 2)."),
              "x": ParamSpec.offset.schema("Offset of its centre across, as a fraction of the frame's width (0 is centred, 0.5 is the right edge)."),
              "y": ParamSpec.offset.schema("Offset down, as a fraction of the frame's height (0 is centred, positive is lower)."),
              "rotation": ParamSpec.rotation.schema("Degrees clockwise about the picture's centre (0 is upright)."),
              "keyframes": ["type": "array", "description": "Scale, position and rotation at moments in the clip, eased between them (a tilt, a turn, a push that follows a subject). They replace zoom and X/Y moves; [] removes them. A field left out takes the clip's own value.",
                            "items": ["type": "object", "properties": [
                                "time": num("Seconds into the clip."), "scale": num("As scale."), "x": num("As x."), "y": num("As y."),
                                "rotation": num("As rotation."), "smooth": ["type": "boolean", "description": "Eased into this keyframe (default true), or at an even pace."]],
                                      "required": ["time"]]],
              "focus_x": num("Instead of x: the point to frame, across the picture (0 left edge, 0.5 centre, 1 right edge). Scaled up, the picture is placed so that point is centred, as near as its edges allow."),
              "focus_y": num("Instead of y: the point to frame, down the picture (0 top, 0.5 centre, 1 bottom)."),
              "zoom": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate: in (zoom_from/full frame to this framing), in_out (in, hold, back out at the end), out (from this framing back to zoom_from/full frame), or off (stay at this framing)."],
              "zoom_from": num("Starting scale when animating zoom (default 1.0, full frame)."),
              "zoom_seconds": num("How long each move takes (default a quarter of the clip, 0.5 to 2 seconds)."),
              "zoom_start": num("Seconds into the clip when the move starts: for in and in_out, when it starts moving in (default 0); for out, when it starts moving out (default so it ends with the clip)."),
              "zoom_smooth": ["type": "boolean", "description": "Eased in and out (the default), or false for an even pace."],
              "x_move": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate X (pan): in (x_from to x), in_out (move and back), out (x back to x_from), or off."],
              "x_from": num("Starting X offset when animating X (same units as x; default 0). Passing x_from without x_move enables a full-clip linear/eased pan."),
              "from_focus_x": num("Instead of x_from: starting focus point across the picture (0 left, 0.5 centre, 1 right)."),
              "x_seconds": num("Duration of the X move in seconds (defaults to the full clip when x_from is given, or a quarter of the clip)."),
              "x_start": num("Seconds into the clip when the X move starts."),
              "x_smooth": ["type": "boolean", "description": "Eased X move (default true), or false for constant-speed linear pan."],
              "y_move": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate Y (tilt): in (y_from to y), in_out (move and back), out (y back to y_from), or off."],
              "y_from": num("Starting Y offset when animating Y (same units as y; default 0). Passing y_from without y_move enables a full-clip pan/tilt."),
              "from_focus_y": num("Instead of y_from: starting focus point down the picture (0 top, 0.5 centre, 1 bottom)."),
              "y_seconds": num("Duration of the Y move in seconds."),
              "y_start": num("Seconds into the clip when the Y move starts."),
              "y_smooth": ["type": "boolean", "description": "Eased Y move (default true), or false for constant-speed linear motion."],
              "reset": ["type": "boolean", "description": "Back to fitted and centred, with no zoom or position animation."]],
             required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            guard c.isTransformable else { throw MCPToolError(c.kind == .text ? "Titles are placed with set_title_style." : "Sound has no picture to move.") }
            var tf = args["reset"] as? Bool == true ? ClipTransform() : (c.transform ?? ClipTransform())
            if let s = double(args["scale"]) { tf.scale = s.clamped(to: ParamSpec.scale.range) }
            if let x = double(args["x"]) { tf.x = ParamSpec.offset.clamp(x) }
            if let y = double(args["y"]) { tf.y = ParamSpec.offset.clamp(y) }
            if let r = double(args["rotation"]) {
                let deg = r.clamped(to: ParamSpec.rotation.range)
                tf.rotation = abs(deg) < 1e-9 ? nil : deg
            }
            // Moves replace keyframes; keyframes replace moves.
            if args["zoom"] != nil || args["x_move"] != nil || args["y_move"] != nil || args["x_from"] != nil || args["y_from"] != nil {
                tf.keyframes = nil
            }
            // Zoom: from the full frame to this framing over the clip (as the Scale field's zoom button).
            if let z = args["zoom"] as? String {
                switch z {
                case "off":
                    tf.zoom = nil
                case "in", "in_out", "out":
                    let mode: ZoomMove.Mode = z == "in" ? .zoomIn : z == "out" ? .zoomOut : .inOut
                    let length = c.duration
                    if double(args["scale"]) == nil, tf.scale <= 1.01 { tf.scale = 2 }
                    var move = ZoomMove.starter(mode, length: length)
                    let m = double(args["zoom_seconds"]).map { min(max($0, 0.05), mode == .inOut ? length / 2 : length) }
                        ?? (move.p2 - move.p1 > 0 ? move.p2 - move.p1 : move.p4 - move.p3)
                    let start = double(args["zoom_start"])
                    switch mode {
                    case .zoomIn:
                        move.p1 = start ?? 0; move.p2 = move.p1 + m; move.p3 = length; move.p4 = length
                    case .zoomOut:
                        move.p1 = 0; move.p2 = 0; move.p3 = start ?? (length - m); move.p4 = move.p3 + m
                    case .inOut:
                        move.p1 = start ?? 0; move.p2 = move.p1 + m; move.p3 = max(move.p2, length - m); move.p4 = length
                    }
                    if let smooth = args["zoom_smooth"] as? Bool { move.smooth = smooth }
                    if let from = double(args["zoom_from"]) {
                        let clamped = from.clamped(to: ParamSpec.scale.range)
                        move.from = abs(clamped - 1) < 1e-4 ? nil : clamped
                    }
                    move.fit(length: length)
                    tf.zoom = move
                default:
                    throw MCPToolError("zoom is in, in_out, out or off.")
                }
            } else {
                if let smooth = args["zoom_smooth"] as? Bool { tf.zoom?.smooth = smooth }
                if let from = double(args["zoom_from"]) {
                    let clamped = from.clamped(to: ParamSpec.scale.range)
                    tf.zoom?.from = abs(clamped - 1) < 1e-4 ? nil : clamped
                }
            }
            // A point to frame: the picture is moved so that point is centred (kept within its edges when it fills).
            if let fx = double(args["focus_x"]) { tf.x = (-(fx.clamped(to: 0...1) - 0.5) * tf.scale).clamped(to: ParamSpec.offset.range) }
            if let fy = double(args["focus_y"]) { tf.y = (-(fy.clamped(to: 0...1) - 0.5) * tf.scale).clamped(to: ParamSpec.offset.range) }

            // Animated X and Y position moves (pan / tilt / dolly).
            func parseAxisMove(prefix: String, focusKey: String, existing: AxisMove?) throws -> AxisMove? {
                let explicitMode = args["\(prefix)_move"] as? String
                let fromRaw = double(args["\(prefix)_from"])
                let fromFocus = double(args[focusKey]).map { (-(($0.clamped(to: 0...1)) - 0.5) * tf.scale).clamped(to: ParamSpec.offset.range) }
                let fromVal = (fromFocus ?? fromRaw)?.clamped(to: ParamSpec.offset.range)
                let smoothArg = args["\(prefix)_smooth"] as? Bool
                let secArg = double(args["\(prefix)_seconds"])
                let startArg = double(args["\(prefix)_start"])
                let modeStr = explicitMode ?? (fromVal != nil && existing == nil ? "in" : nil)
                if let mStr = modeStr {
                    switch mStr {
                    case "off":
                        return nil
                    case "in", "in_out", "out":
                        let mode: ZoomMove.Mode = mStr == "in" ? .zoomIn : mStr == "out" ? .zoomOut : .inOut
                        let length = c.duration
                        let from = fromVal ?? existing?.from ?? 0
                        var move = AxisMove.starter(mode, from: from, length: length)
                        // Full-clip pan by default when starting from explicit `from` in `in` mode without `*_seconds`.
                        let defaultSpan = (explicitMode == nil && mode == .zoomIn) ? length : (move.p2 - move.p1 > 0 ? move.p2 - move.p1 : move.p4 - move.p3)
                        let span = secArg.map { min(max($0, 0.05), mode == .inOut ? length / 2 : length) } ?? defaultSpan
                        switch mode {
                        case .zoomIn:
                            move.p1 = startArg ?? 0; move.p2 = move.p1 + span; move.p3 = length; move.p4 = length
                        case .zoomOut:
                            move.p1 = 0; move.p2 = 0; move.p3 = startArg ?? (length - span); move.p4 = move.p3 + span
                        case .inOut:
                            move.p1 = startArg ?? 0; move.p2 = move.p1 + span; move.p3 = max(move.p2, length - span); move.p4 = length
                        }
                        move.smooth = smoothArg ?? existing?.smooth ?? true
                        move.fit(length: length)
                        return move
                    default:
                        throw MCPToolError("\(prefix)_move is in, in_out, out or off.")
                    }
                }
                guard var cur = existing else { return nil }
                if let fromVal { cur.from = fromVal }
                if let smoothArg { cur.smooth = smoothArg }
                if secArg != nil || startArg != nil {
                    let length = c.duration
                    let span = secArg.map { min(max($0, 0.05), cur.mode == .inOut ? length / 2 : length) }
                        ?? (cur.mode == .zoomOut ? cur.p4 - cur.p3 : cur.p2 - cur.p1)
                    switch cur.mode {
                    case .zoomIn:
                        cur.p1 = startArg ?? cur.p1; cur.p2 = cur.p1 + span; cur.p3 = length; cur.p4 = length
                    case .zoomOut:
                        cur.p1 = 0; cur.p2 = 0; cur.p3 = startArg ?? (length - span); cur.p4 = cur.p3 + span
                    case .inOut:
                        cur.p1 = startArg ?? cur.p1; cur.p2 = cur.p1 + span; cur.p3 = max(cur.p2, length - span); cur.p4 = length
                    }
                    cur.fit(length: length)
                }
                return cur
            }
            tf.xMove = try parseAxisMove(prefix: "x", focusKey: "from_focus_x", existing: tf.xMove)
            tf.yMove = try parseAxisMove(prefix: "y", focusKey: "from_focus_y", existing: tf.yMove)
            tf.clampOffsets()
            if let raw = args["keyframes"] {
                guard let list = raw as? [[String: Any]] else { throw MCPToolError("keyframes is a list of {time, scale, x, y, rotation, smooth}.") }
                var keys: [TransformKey] = []
                for o in list {
                    guard let time = double(o["time"]) else { throw MCPToolError("Each keyframe needs a time.") }
                    guard time >= -1e-6, time <= c.duration + 1e-6 else {
                        throw MCPToolError("Keyframe time \(time) is outside the clip (0...\(round3(c.duration))).")
                    }
                    keys.append(TransformKey(time: time.clamped(to: 0...c.duration),
                                             scale: (double(o["scale"]) ?? tf.scale).clamped(to: ParamSpec.scale.range),
                                             x: (double(o["x"]) ?? tf.x).clamped(to: ParamSpec.offset.range),
                                             y: (double(o["y"]) ?? tf.y).clamped(to: ParamSpec.offset.range),
                                             rotation: (double(o["rotation"]) ?? tf.rotation ?? 0).clamped(to: ParamSpec.rotation.range),
                                             smooth: o["smooth"] as? Bool ?? true))
                }
                keys.sort { $0.time < $1.time }
                tf.keyframes = keys.isEmpty ? nil : keys
                if !keys.isEmpty { tf.zoom = nil; tf.xMove = nil; tf.yMove = nil }
            }
            let set = tf
            try await perform([.change(c.id, "Transform") { q in if let i = q.index(of: c.id) { q.clips[i].transform = set.isIdentity ? nil : set } }], model, who, draft)
            return json(clipsJSON([c.id], now()))
        }
    }

    struct SetTitleStyle: MCPToolBody {
        static let definition = tool("set_title_style", "Title style", "A title's words and look. Leave out what shouldn't change.",
             ["clip_id": str("A title clip's id."), "text": str("The words."), "font": str("A font family installed on this Mac, or \"System\"."),
              "size": ParamSpec.titleSize.schema("Points, for a 1080-pixel-tall frame (default 110)."), "bold": ["type": "boolean"],
              "letter_spacing": ParamSpec.letterSpacing.schema("Extra space between letters, as a percent of the size (default 0). 10-30 suits wide, airy capitals."),
              "animation_in": ["type": "string", "enum": TitleAnimation.Entrance.allCases.map(\.rawValue),
                               "description": "How it comes on: rise (up into place), drop (down into place), pop (grows in with a little overshoot), typewriter (a letter at a time), words (a word at a time), none. Each fades in as it moves; it adds to any set_audio fade."],
              "animation_out": ["type": "string", "enum": TitleAnimation.Exit.allCases.map(\.rawValue),
                                "description": "How it goes off: rise (up and away), drop (down and away), pop (shrinks), none. Each fades out as it moves."],
              "animation_in_duration": ParamSpec.animationDuration.schema("Seconds the entrance takes (default 0.6). A typewriter of a long title wants longer."),
              "animation_out_duration": ParamSpec.animationDuration.schema("Seconds the exit takes (default 0.4)."),
              "color": str("Hex, like #FFFFFF."), "x": num("Its centre across, 0 (left) to 1 (right)."), "y": num("Its centre down, 0 (top) to 1 (bottom)."),
              "outline": ["type": "boolean", "description": "An outline round the letters, on or off."],
              "outline_color": str("Hex, like #000000 (turns the outline on)."),
              "outline_width": ParamSpec.outlineWidth.schema("Points, for a 1080-pixel-tall frame (default 6; turns the outline on)."),
              "shadow": ["type": "boolean", "description": "A soft drop shadow, on or off (helps light text over bright footage)."],
              "shadow_color": str("Hex (default #000000; turns the shadow on)."),
              "shadow_opacity": ParamSpec.titleShadowOpacity.schema("How dark (default 0.6; turns the shadow on)."),
              "shadow_blur": ParamSpec.titleShadowBlur.schema("Softness in points, for a 1080-pixel-tall frame (default 14; turns the shadow on)."),
              "shadow_distance": ParamSpec.titleShadowDistance.schema("How far down, in points for a 1080-pixel-tall frame (default 5; turns the shadow on).")],
             required: ["clip_id"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            guard c.kind == .text else { throw MCPToolError("That clip isn't a title.") }
            var font: String?
            if let f = (args["font"] as? String)?.trimmingCharacters(in: .whitespaces) {
                if f.lowercased() == "system" || f.isEmpty {
                    font = ""
                } else {
                    guard let family = NSFontManager.shared.availableFontFamilies.first(where: { $0.caseInsensitiveCompare(f) == .orderedSame }) else {
                        throw MCPToolError("\(f) isn't installed on this Mac. Try System, Helvetica Neue, Futura, Avenir Next, Georgia or Didot.")
                    }
                    font = family
                }
            }
            let color = try colorArg(args["color"])
            let words = args["text"] as? String
            let size = double(args["size"]).map { ParamSpec.titleSize.clamp($0) }
            let bold = args["bold"] as? Bool
            let spacing = double(args["letter_spacing"]).map { ParamSpec.letterSpacing.clamp($0) }
            var entrance: TitleAnimation.Entrance?, exit: TitleAnimation.Exit?
            if let v = args["animation_in"] as? String {
                guard let e = TitleAnimation.Entrance(rawValue: v) else { throw MCPToolError("animation_in is one of \(TitleAnimation.Entrance.allCases.map(\.rawValue).joined(separator: ", ")).") }
                entrance = e
            }
            if let v = args["animation_out"] as? String {
                guard let e = TitleAnimation.Exit(rawValue: v) else { throw MCPToolError("animation_out is one of \(TitleAnimation.Exit.allCases.map(\.rawValue).joined(separator: ", ")).") }
                exit = e
            }
            let inDuration = double(args["animation_in_duration"]).map { ParamSpec.animationDuration.clamp($0) }
            let outDuration = double(args["animation_out_duration"]).map { ParamSpec.animationDuration.clamp($0) }
            let animationSet = entrance != nil || exit != nil || inDuration != nil || outDuration != nil
            let x = double(args["x"]).map { $0.clamped(to: 0...1) }, y = double(args["y"]).map { $0.clamped(to: 0...1) }
            let outlineOn = args["outline"] as? Bool, outlineColor = try colorArg(args["outline_color"])
            let outlineWidth = double(args["outline_width"]).map { ParamSpec.outlineWidth.clamp($0) }
            let shadowOn = args["shadow"] as? Bool, shadowColor = try colorArg(args["shadow_color"])
            let shadowOpacity = double(args["shadow_opacity"]).map { ParamSpec.titleShadowOpacity.clamp($0) }
            let shadowBlur = double(args["shadow_blur"]).map { ParamSpec.titleShadowBlur.clamp($0) }
            let shadowDistance = double(args["shadow_distance"]).map { ParamSpec.titleShadowDistance.clamp($0) }
            let outlineSet = outlineOn != nil || outlineColor != nil || outlineWidth != nil
            let shadowSet = shadowOn != nil || shadowColor != nil || shadowOpacity != nil || shadowBlur != nil || shadowDistance != nil
            guard font != nil || color != nil || words != nil || size != nil || bold != nil || spacing != nil || x != nil || y != nil || outlineSet || shadowSet || animationSet else {
                throw MCPToolError("Give at least one of text, font, size, bold, letter_spacing, color, x, y, outline…, shadow…, animation….")
            }
            var edits: [MagicEdit] = []
            if let words { edits.append(.type(c.id, words)) }
            edits.append(.change(c.id, "Title style") { q in
                guard let i = q.index(of: c.id) else { return }
                if let font { q.clips[i].text.fontName = font }
                if let color { q.clips[i].text.color = color }
                if let size { q.clips[i].text.size = size }
                if let bold { q.clips[i].text.bold = bold }
                if let spacing { q.clips[i].text.letterSpacing = spacing }
                if animationSet {
                    var a = q.clips[i].text.animation ?? TitleAnimation()
                    if let entrance { a.entrance = entrance }
                    if let exit { a.exit = exit }
                    if let inDuration { a.inDuration = inDuration }
                    if let outDuration { a.outDuration = outDuration }
                    q.clips[i].text.animation = a.isNone ? nil : a
                }
                if let x { q.clips[i].text.x = x }
                if let y { q.clips[i].text.y = y }
                if outlineSet {
                    var o = q.clips[i].text.outline ?? TextOutline()
                    o.on = outlineOn ?? true
                    if let outlineColor { o.color = outlineColor }
                    if let outlineWidth { o.width = outlineWidth }
                    q.clips[i].text.outline = o
                }
                if shadowSet {
                    var s = q.clips[i].text.shadow ?? TextShadow()
                    s.on = shadowOn ?? true
                    if let shadowColor { s.color = shadowColor }
                    if let shadowOpacity { s.opacity = shadowOpacity }
                    if let shadowBlur { s.blur = shadowBlur }
                    if let shadowDistance { s.distance = shadowDistance }
                    q.clips[i].text.shadow = s
                }
            })
            try await perform(edits, model, who, draft)
            return json(clipsJSON([c.id], now()))
        }
    }

    struct SetSolidColor: MCPToolBody {
        static let definition = tool("set_solid_color", "Solid color", "Changes a solid's color.", ["clip_id": str("A solid's id."), "color": str("Hex, like #1A1A1A.")], required: ["clip_id", "color"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let c = try clipArg(args, p)
            guard c.kind == .solid else { throw MCPToolError("That clip isn't a solid.") }
            guard let color = try colorArg(args["color"]) else { throw MCPToolError("color is needed, like #000000.") }
            try await perform([.change(c.id, "Color") { q in if let i = q.index(of: c.id) { q.clips[i].color = color } }], model, who, draft)
            return json(clipsJSON([c.id], now()))
        }
    }
}
