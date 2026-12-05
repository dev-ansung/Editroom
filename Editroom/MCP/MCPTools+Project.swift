import AppKit
import Foundation

/// The project, its tracks, playback and delivery.
extension MCPTools {
    static let projectTools: [any MCPToolBody.Type] = [GetProject.self, SetSequence.self, AddTrack.self, SetTrack.self, Playback.self, History.self, AutoEdit.self, SaveProject.self, NewProject.self, OpenProject.self, Export.self, ExportStatus.self]

    struct GetProject: MCPToolBody {
        static let definition = tool("get_project", "Get project", "The sequence (size, frame rate, length), tracks, and every clip with its id, track, times, source, grade, sound and transition. Also lists the build's capabilities by name.", readOnly: true)
        let call: Call

        func run() async throws -> [[String: Any]] {
            return json(projectJSON(p, title: model.title, playhead: draft?.playhead ?? model.playhead))
        }
    }

    struct SetSequence: MCPToolBody {
        static let definition = tool("set_sequence", "Set sequence", "The frame size, frame rate and dynamic range of the cut.", ["width": ["type": "integer"], "height": ["type": "integer"], "fps": num("23.976, 24, 25, 29.97, 30, 50, 59.94, 60, 100, 119.88 or 120."),
             "hdr": ["type": "boolean", "description": "true: HDR (HLG): HDR footage keeps its highlights in the viewer and the export (10-bit HEVC); false: SDR (Rec.709)."]])
        let call: Call

        func run() async throws -> [[String: Any]] {
            var size: (Int, Int)?
            if let w = args["width"] as? Int, let h = args["height"] as? Int {
                guard w >= 16, h >= 16, w <= 8192, h <= 8192 else { throw MCPToolError("Width and height are 16…8192.") }
                size = (w, h)
            }
            let fps = (args["fps"] as? Double).map(EditorModel.standardFPS)
            let hdr = args["hdr"] as? Bool
            if let draft {
                draft.apply([.change(nil, "Sequence") { proj in
                    if let size { proj.width = size.0; proj.height = size.1 }
                    if let fps { proj.fps = fps }
                    if let hdr { proj.hdr = hdr ? true : nil }
                    proj.settingsLocked = true
                }])
            } else {
                if let size { model.setSequence(width: size.0, height: size.1) }
                if let fps { model.setFPS(fps) }
                if let hdr { model.setHDR(hdr) }
            }
            let q = now()
            return json(["width": q.width, "height": q.height, "fps": q.fps, "hdr": q.isHDR])
        }
    }

    struct AddTrack: MCPToolBody {
        static let definition = tool("add_track", "Add track", "Adds an empty track on top of the others of its kind.", ["kind": ["type": "string", "enum": ["video", "audio"]]], required: ["kind"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let kind: TrackKind = (args["kind"] as? String) == "audio" ? .audio : .video
            if let draft { draft.apply([addTrackEdit(kind, id: UUID())]) } else { model.addTrack(kind) }
            let tracks = now().tracks(kind)
            return text("Added \(kind == .video ? "V" : "A")\(tracks.count).")
        }
    }

    struct SetTrack: MCPToolBody {
        static let definition = tool("set_track", "Set track", "A track's switches and level.",
             ["track": str("V1, V2… or A1, A2…"), "hidden": ["type": "boolean", "description": "Video tracks."], "muted": ["type": "boolean", "description": "Audio tracks."],
              "solo": ["type": "boolean", "description": "Audio tracks."], "locked": ["type": "boolean"], "gain_db": ParamSpec.gainDB.schema("Audio tracks, in dB.")],
             required: ["track"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            guard let tn = args["track"] as? String else { throw MCPToolError("track is needed (V1, A1…).") }
            let isVideo = tn.uppercased().hasPrefix("V")
            let kind: TrackKind = isVideo ? .video : .audio
            let n = tn.uppercased().trimmingCharacters(in: .whitespaces)
            guard let i = Int(n.dropFirst()), i >= 1, i <= p.tracks(kind).count else { throw MCPToolError("There's no \(tn).") }
            let id = p.tracks(kind)[i - 1].id
            let hidden = args["hidden"] as? Bool, muted = args["muted"] as? Bool, solo = args["solo"] as? Bool, locked = args["locked"] as? Bool
            let gain = double(args["gain_db"]).map { ParamSpec.gainDB.clamp($0) }
            guard hidden != nil || muted != nil || solo != nil || locked != nil || gain != nil else {
                throw MCPToolError("Give hidden, muted, solo, locked or gain_db.")
            }
            try await perform([.change(nil, "Track") { q in
                func edit(_ t: inout Track) {
                    if let hidden { t.hidden = hidden }
                    if let muted { t.muted = muted }
                    if let solo { t.solo = solo }
                    if let locked { t.locked = locked }
                    if let gain { t.gainDB = gain }
                }
                if let j = q.videoTracks.firstIndex(where: { $0.id == id }) { edit(&q.videoTracks[j]) }
                if let j = q.audioTracks.firstIndex(where: { $0.id == id }) { edit(&q.audioTracks[j]) }
            }], model, who, draft)
            let t = now().tracks(kind)[i - 1]
            return json(["track": n, "hidden": t.hidden, "muted": t.muted, "solo": t.solo, "locked": t.locked, "gain_db": round3(t.gainDB)])
        }
    }

    struct Playback: MCPToolBody {
        static let definition = tool("playback", "Playback", "Play, pause or move the playhead.", ["action": ["type": "string", "enum": ["play", "pause", "seek"]], "time": num("For seek.")], required: ["action"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            if let draft {
                // Nothing plays during a Magic edit; seeking moves get_frame's default time.
                if args["action"] as? String == "seek" { draft.playhead = max(0, try numArg(args, "time")) }
                return text("Playhead at \(String(format: "%.3f", draft.playhead))s. Playback is off while making a Magic edit; use get_frame to see the cut.")
            }
            switch args["action"] as? String {
            case "play": model.play()
            case "pause": model.pause()
            case "seek": model.seek(to: max(0, try numArg(args, "time")))
            default: throw MCPToolError("action is play, pause or seek.")
            }
            return text("Playhead at \(String(format: "%.3f", model.playhead))s, \(model.isPlaying ? "playing" : "paused").")
        }
    }

    struct History: MCPToolBody {
        static let definition = tool("history", "Undo or redo", "Undoes or redoes the last change (each tool call is one change).", ["action": ["type": "string", "enum": ["undo", "redo"]]], required: ["action"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            if let draft {
                switch args["action"] as? String {
                case "undo":
                    guard draft.canUndo else { throw MCPToolError("Nothing to undo.") }
                    draft.undo()
                case "redo":
                    guard draft.canRedo else { throw MCPToolError("Nothing to redo.") }
                    draft.redo()
                default: throw MCPToolError("action is undo or redo.")
                }
                return text("Done. \(draft.project.clips.count) clips on the timeline.")
            }
            switch args["action"] as? String {
            case "undo":
                guard model.canUndo else { throw MCPToolError("Nothing to undo.") }
                model.undo()
            case "redo":
                guard model.canRedo else { throw MCPToolError("Nothing to redo.") }
                model.redo()
            default: throw MCPToolError("action is undo or redo.")
            }
            return text("Done. \(model.project.clips.count) clips on the timeline.")
        }
    }

    struct AutoEdit: MCPToolBody {
        static let definition = tool("auto_edit", "Auto edit", "Builds a whole cut from the library on its own: best moments, cut to the beat of a song if there is one, titled. Replaces what's on the timeline (one undo brings it back).")
        let call: Call

        func run() async throws -> [[String: Any]] {
            try notInMagic()
            while MagicShow.isRunning || MagicState.shared.busy { try? await Task.sleep(nanoseconds: 50_000_000) }
            MagicShow.start(model: model, fromMouse: false)
            try? await Task.sleep(nanoseconds: 100_000_000)
            while MagicShow.isRunning || MagicState.shared.busy { try? await Task.sleep(nanoseconds: 100_000_000) }
            return json(projectJSON(model.project, title: model.title, playhead: model.playhead))
        }
    }

    struct SaveProject: MCPToolBody {
        static let definition = tool("save_project", "Save project", "Saves the project to its file. path (a .room file) saves it there instead: needed the first time, and afterwards it saves a copy there and keeps working in the copy. It never replaces another file.",
             ["path": str("An absolute path for a .room file, in a folder that exists.")])
        let call: Call

        func run() async throws -> [[String: Any]] {
            try notInMagic()
            guard let path = args["path"] as? String else {
                guard model.fileURL != nil else { throw MCPToolError("This project has never been saved: give a path for it.") }
                model.save()
                return json(["saved": model.fileURL?.path ?? ""])
            }
            var url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
            guard (path as NSString).expandingTildeInPath.hasPrefix("/") else { throw MCPToolError("Give an absolute path.") }
            if url.pathExtension.lowercased() != "room" { url.appendPathExtension("room") }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isDir), isDir.boolValue else {
                throw MCPToolError("There's no folder \(url.deletingLastPathComponent().path).")
            }
            if FileManager.default.fileExists(atPath: url.path), url != model.fileURL?.standardizedFileURL {
                throw MCPToolError("\(url.lastPathComponent) already exists there; pick another name.")
            }
            guard model.save(to: url) else { throw MCPToolError("Couldn't save to \(url.path).") }
            return json(["saved": url.path])
        }
    }

    struct NewProject: MCPToolBody {
        static let definition = tool("new_project", "New project", "Opens a new, empty project in a tab of its own and puts it in front; the other tabs keep their work. Every tool then works on the new one. Its media library starts empty.",
             ["width": ["type": "integer"], "height": ["type": "integer"], "fps": num("23.976, 24, 25, 29.97, 30, 50, 59.94, 60, 100, 119.88 or 120.")])
        let call: Call

        func run() async throws -> [[String: Any]] {
            try notInMagic()
            var size: (Int, Int)?
            if let w = args["width"] as? Int, let h = args["height"] as? Int {
                guard w >= 16, h >= 16, w <= 8192, h <= 8192 else { throw MCPToolError("Width and height are 16…8192.") }
                size = (w, h)
            }
            let fps = (args["fps"] as? Double).map(EditorModel.standardFPS)
            let workspace = Workspace.shared
            let before = workspace.active
            workspace.newTab()
            let fresh = workspace.active
            guard fresh !== before else { throw MCPToolError("A new project can't be opened right now.") }
            if let size { fresh.setSequence(width: size.0, height: size.1) }
            if let fps { fresh.setFPS(fps) }
            return json(["name": fresh.title, "width": fresh.project.width, "height": fresh.project.height, "fps": fresh.project.fps,
                         "tabs": workspace.tabs.count])
        }
    }

    struct OpenProject: MCPToolBody {
        static let definition = tool("open_project", "Open project", "Opens a .room project in a tab of its own (or brings it to the front if it's open) and puts it in front. Every tool then works on it.",
             ["path": str("An absolute path to a .room file.")], required: ["path"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            try notInMagic()
            guard let path = args["path"] as? String else { throw MCPToolError("Give the project's path.") }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
            guard EditorModel.isProjectFile(url) else { throw MCPToolError("\(url.lastPathComponent) isn't an Editroom project (.room).") }
            guard FileManager.default.fileExists(atPath: url.path) else { throw MCPToolError("There's no file at \(url.path).") }
            let workspace = Workspace.shared
            workspace.open(url)
            let front = workspace.active
            for _ in 0..<250 where front.openPath != url.path { try? await Task.sleep(nanoseconds: 20_000_000) }
            guard front.openPath == url.path else { throw MCPToolError("Couldn't open \(url.lastPathComponent).") }
            return json(["name": front.title, "path": url.path, "clips": front.project.clips.count, "media": front.project.assets.count])
        }
    }

    struct Export: MCPToolBody {
        static let definition = tool("export", "Export", "Exports the cut to a file, in the background (export_status says how it's going, or set wait). Saved in the folder the person last exported to (else beside the project, else Movies); never over an existing file. Not available while making a Magic edit.",
             ["name": str("File name, without extension (default: the project's)."),
              "format": ["type": "string", "enum": ["video", "audio"], "description": "An MP4, or a WAV of the sound (default video)."],
              "shape": ["type": "string", "enum": ["original", "vertical", "square", "portrait"], "description": "original is the sequence's own shape; vertical 9:16, square 1:1 and portrait 4:5 crop it."],
              "height": ["type": "integer", "description": "Output height in pixels (for vertical, square and portrait: the short side), e.g. 720, 1080, 2160. Default: the sequence's."],
              "codec": ["type": "string", "enum": ["h264", "hevc"]], "quality": ["type": "string", "enum": ["high", "web"]],
              "include_audio": ["type": "boolean", "description": "Default true."],
              "loudness": num("Target loudness in LUFS: -14 for YouTube and social, -16 for podcasts, -23 for broadcast. Peaks are limited to −1 dBTP, as Premiere does; the result says the loudness reached. Leave out to keep the levels."),
              "range_only": ["type": "boolean", "description": "Just the in/out range (see set_in_out)."],
              "reframe_x": num("For a crop: which part to keep, 0 (left) to 1 (right). Default 0.5."),
              "reframe_y": num("For a crop: 0 (top) to 1 (bottom). Default 0.5."),
              "wait": ["type": "boolean", "description": "Wait until it's done (up to about 4 minutes) instead of returning straight away."]])
        let call: Call

        func run() async throws -> [[String: Any]] {
            if draft != nil { throw MCPToolError("export isn't available while making a Magic edit; the person can export it when it's done.") }
            model.commitLive()
            let q = model.project
            guard !q.clips.isEmpty else { throw MCPToolError("The timeline is empty.") }
            var s = ExportSettings()
            if (args["format"] as? String) == "audio" { s.format = .wav }
            if let shape = args["shape"] as? String {
                guard let v = ExportSettings.Shape(rawValue: shape) else { throw MCPToolError("shape is original, vertical, square or portrait.") }
                s.shape = v
            }
            if let h = args["height"] as? Int {
                guard (144...4320).contains(h) else { throw MCPToolError("height is 144…4320.") }
                s.height = h
            }
            if (args["codec"] as? String) == "hevc" { s.codec = .hevc }
            if (args["quality"] as? String) == "web" { s.quality = .web }
            if let a = args["include_audio"] as? Bool { s.includeAudio = a }
            if let l = double(args["loudness"]) {
                guard (-40...(-5)).contains(l) else { throw MCPToolError("loudness is a LUFS target, -40…-5 (like -14).") }
                s.loudness = l
            }
            if args["range_only"] as? Bool == true {
                guard q.playRange != nil else { throw MCPToolError("There's no in/out range; set_in_out sets one.") }
                s.rangeOnly = true
            }
            s.reframe = CGPoint(x: (double(args["reframe_x"]) ?? 0.5).clamped(to: 0...1), y: (double(args["reframe_y"]) ?? 0.5).clamped(to: 0...1))
            if s.format == .wav, !q.clips.contains(where: { $0.kind == .audio }) { throw MCPToolError("There's no sound on the timeline.") }
            // Where the person last exported to, else beside the project, else Movies.
            let fm = FileManager.default
            var isDir: ObjCBool = false
            let folder: URL = {
                if let d = q.exportDir, fm.fileExists(atPath: d, isDirectory: &isDir), isDir.boolValue { return URL(fileURLWithPath: d) }
                if let f = model.fileURL?.deletingLastPathComponent() { return f }
                return fm.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            }()
            var base = ((args["name"] as? String) ?? q.exportName ?? model.title).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            if base.isEmpty { base = model.title }
            var url = folder.appendingPathComponent(base + "." + s.fileExtension)
            var n = 2
            while fm.fileExists(atPath: url.path) || model.exports.items.contains(where: { $0.url == url }) {
                url = folder.appendingPathComponent("\(base) \(n).\(s.fileExtension)")
                n += 1
            }
            model.exports.add(project: q, media: model.media, settings: s, url: url)
            let size = s.renderSize(for: s.output(q))
            var out: [String: Any] = ["file": url.path, "size": s.format == .wav ? "audio" : "\(Int(size.width))×\(Int(size.height))",
                                      "status": "started"]
            if args["wait"] as? Bool == true {
                let started = Date()
                while Date().timeIntervalSince(started) < 240 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let item = model.exports.items.first(where: { $0.url == url }) else { break }
                    switch item.status {
                    case .done:
                        out["status"] = "done"
                        if let r = item.reached { out.merge(MCPTools.loudnessJSON(r, target: item.settings.loudness)) { $1 } }
                        return json(out)
                    case .failed(let why): throw MCPToolError("The export failed: \(why)")
                    case .cancelled: out["status"] = "cancelled"; return json(out)
                    default: continue
                    }
                }
                out["status"] = "still exporting; export_status says when it's done"
            }
            return json(out)
        }
    }

    struct ExportStatus: MCPToolBody {
        static let definition = tool("export_status", "Export status", "Exports started from Editroom (by anyone): their files and whether they're waiting, running, done or failed.", readOnly: true)
        let call: Call

        func run() async throws -> [[String: Any]] {
            let items = model.exports.items.map { item -> [String: Any] in
                let status: String = switch item.status {
                case .waiting: "waiting"
                case .running: "running"
                case .done: "done"
                case .failed(let why): "failed: \(why)"
                case .cancelled: "cancelled"
                }
                var d: [String: Any] = ["file": item.url.path, "status": status]
                if let r = item.reached { d.merge(MCPTools.loudnessJSON(r, target: item.settings.loudness)) { $1 } }
                if item.status == .running { d["progress"] = NSDecimalNumber(string: String(format: "%.2f", model.exports.progress)) }
                return d
            }
            if items.isEmpty { return json(["exports": [Any](), "note": "Nothing exporting, and nothing finished recently."] as [String: Any]) }
            return json(["exports": items] as [String: Any])
        }
    }
}
