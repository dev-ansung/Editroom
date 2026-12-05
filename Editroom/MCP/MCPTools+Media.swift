import AppKit
import Foundation

/// The media library: bringing files in, and looking at, hearing and searching them.
extension MCPTools {
    static let mediaTools: [any MCPToolBody.Type] = [ListMedia.self, ImportMedia.self, DownloadMedia.self, AnalyzeMedia.self, GetTranscript.self, LookAtMedia.self, NoteMedia.self, SearchMedia.self, GetFrame.self]

    struct ListMedia: MCPToolBody {
        static let definition = tool("list_media", "List media", "Everything in the library: id, name, kind (video, audio, image), the folder it's in, length, size, frame rate, what it shows, whether people talk in it, and notes saved from looking at it before.", readOnly: true)
        let call: Call

        func run() async throws -> [[String: Any]] {
            // Labels most of the library shares ("structure", "people" in a vlog) don't tell clips apart: left out.
            let tagged = p.assets.compactMap { model.media.sceneTags($0.id) }
            var counts: [String: Int] = [:]
            for t in tagged { for name in Set(t.tags.map(\.name)) { counts[name, default: 0] += 1 } }
            let common = tagged.count >= 4 ? Set(counts.filter { Double($0.value) >= Double(tagged.count) * 0.6 }.keys) : []
            let tree = MediaTree(p)
            return json(p.assets.map { a in
                var d = assetJSON(a, media: model.media, common: common)
                // The folder it's in, for media brought in as a folder ("B-roll / Drone").
                if let at = tree.folder(of: a) { d["folder"] = tree.label(at) }
                return d
            })
        }
    }

    struct ImportMedia: MCPToolBody {
        static let definition = tool("import_media", "Import media", "Adds files to the library. A folder brings in everything in it (and in folders inside it) and stays linked: files added to it later come in too, and list_media gives each item's folder.", ["paths": ["type": "array", "items": ["type": "string"], "description": "Absolute paths of files or folders."]], required: ["paths"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            try notInMagic()
            let paths = args["paths"] as? [String] ?? []
            let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            let missing = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }
            guard missing.isEmpty else { throw MCPToolError("No file at " + missing.map(\.path).joined(separator: ", ")) }
            let assets: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles(urls, offerMatch: false) { cont.resume(returning: $0) }
            }
            return json(["imported": assets.map(assetJSON), "failed": urls.count - assets.count])
        }
    }

    struct DownloadMedia: MCPToolBody {
        static let definition = tool("download_media", "Download media", "Downloads one music or sound file you found online and adds it to the library, ready for add_clip. Give the direct link to the audio file (an .mp3, .m4a or .wav), not a web page. Only for music that's free to use; say where you found it and what its licence allows, which is noted beside the file.",
             ["url": str("https link to the audio file itself."), "name": str("What to call it, like the track and artist."),
              "source_page": str("The page you found it on."), "licence": str("What the licence says, for example \"Pixabay Content License: free to use, no attribution required\".")],
             required: ["url", "source_page", "licence"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            guard let link = args["url"] as? String, let url = URL(string: link.trimmingCharacters(in: .whitespaces)) else {
                throw MCPToolError("url is needed: the https link to the audio file.")
            }
            let folder = MediaDownload.folder(for: model.fileURL)
            let file: URL
            do {
                file = try await MediaDownload.fetch(url, name: args["name"] as? String, sourcePage: args["source_page"] as? String,
                                                     licence: args["licence"] as? String, into: folder)
            } catch let e as MediaDownload.Failure {
                throw MCPToolError(e.message)
            }
            let assets: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([file], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard let asset = assets.first else { throw MCPToolError("Downloaded it, but couldn't add it to the library.") }
            draft?.addAsset(asset)
            var out = assetJSON(asset)
            out["saved_to"] = file.path
            return json(["added": out, "note": "In the library now; add it with add_clip."])
        }
    }

    struct AnalyzeMedia: MCPToolBody {
        static let definition = tool("analyze_media", "Analyze media", "For a video or photo: its best moments, scored for focus, exposure, color, faces and steadiness. For music: tempo, beats and where bars start. Done on this Mac; cached.",
             ["asset_id": str("A library item's id."), "moment_length": num("Length of moments to look for, in seconds (default 2).")], required: ["asset_id"], readOnly: true)
        let call: Call

        func run() async throws -> [[String: Any]] {
            let asset = try assetArg(args, p)
            if asset.kind == .audio {
                guard let m = await MediaAnalyzer.music(asset.url) else { throw MCPToolError("Couldn't read the sound in \(asset.name).") }
                let bars = m.beats.indices.filter(m.isBarStart).map { round3(m.beats[$0]) }
                return json(["bpm": round3(m.bpm), "beat_length": round3(m.period), "beat_count": m.beats.count,
                             "first_beat": round3(m.beats.first ?? 0), "bar_starts": Array(bars.prefix(80))])
            }
            guard let a = await MediaAnalyzer.clip(asset.url, kind: asset.kind) else { throw MCPToolError("Couldn't look at \(asset.name).") }
            let length = (args["moment_length"] as? Double) ?? 2
            let score = AutoPlanner.scorer(a.samples)
            let moments = AutoPlanner.moments(a, limit: asset.duration, length: length, score: score)
            let mean = a.samples.map(\.luma).reduce(0, +) / Double(max(1, a.samples.count))
            var out: [String: Any] = [
                "duration": round3(min(a.duration, asset.duration)),
                "best_moments": moments.map { ["start": round3($0.start), "end": round3($0.end), "score": round3($0.score), "faces": $0.faces] },
                "average_brightness": round3(mean),
                "has_faces": a.samples.contains { $0.faces > 0 },
            ]
            if let created = a.created { out["filmed"] = ISO8601DateFormatter().string(from: created) }
            if a.samples.contains(where: { $0.utility == true }) { out["looks_like_a_screenshot_or_document"] = true }
            return json(out)
        }
    }

    struct GetTranscript: MCPToolBody {
        static let definition = tool("get_transcript", "Get transcript", "What's said in a video or sound file, heard on this Mac: its sentences and pauses with their times in the file (and each word's time if you ask). Use it for anything with people talking: to cut pauses, retakes and filler, keep sentences whole, find a moment by what's said, or put pictures over the talking. Made in the background after import; cached.",
             ["asset_id": str("A library item's id."), "words": ["type": "boolean", "description": "Also every word with its start and end (default false)."]], required: ["asset_id"], readOnly: true)
        let call: Call

        func run() async throws -> [[String: Any]] {
            let asset = try assetArg(args, p)
            guard asset.kind != .image, let url = model.media.soundURL(asset.id) else {
                return json(["asset_id": asset.id.uuidString, "status": "no_sound", "note": "\(asset.name) has no sound."])
            }
            guard Transcripts.available else {
                return json(["asset_id": asset.id.uuidString, "status": "unavailable", "note": "Hearing speech needs macOS 26 on this Mac."])
            }
            guard let t = await Transcripts.shared.ready(url) else {
                if Transcripts.shared.state(for: url) == .unsupported, let language = Transcripts.shared.unsupportedLanguage {
                    return json(["asset_id": asset.id.uuidString, "status": "unsupported_language",
                                 "note": "\(language) speech can't be transcribed on this Mac (Apple's on-device speech recognition doesn't have it). The person can choose the speech language in Editroom's Settings › General."])
                }
                return json(["asset_id": asset.id.uuidString, "status": "failed", "note": "Couldn't hear what's said in \(asset.name)."])
            }
            return json(transcriptJSON(t, asset: asset, words: args["words"] as? Bool ?? false))
        }
    }

    struct LookAtMedia: MCPToolBody {
        static let definition = tool("look_at_media", "Look at media", "Shows you a library item: a photo, or frames from across a video in a grid, each marked with its time in the file. Use it to see what's in each shot before choosing.",
             ["asset_id": str("A library item's id."), "frames": ["type": "integer", "description": "How many frames from across a video (default 6, at most 12)."],
              "times": ["type": "array", "items": ["type": "number"], "description": "Or exactly which times in the file to show, in seconds (at most 12)."]],
             required: ["asset_id"], readOnly: true)
        let call: Call

        func run() async throws -> [[String: Any]] {
            let asset = try assetArg(args, p)
            guard asset.kind != .audio else { throw MCPToolError("\(asset.name) is sound only; analyze_media finds its beats.") }
            let frames = (args["frames"] as? Int) ?? 6
            let times = (args["times"] as? [Any])?.compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
            guard let sheet = await ContactSheet.make(asset, frames: frames, around: times) else { throw MCPToolError("Couldn't look at \(asset.name).") }
            let note = asset.kind == .image ? "\(asset.name), a photo." :
                "\(asset.name), \(round3(asset.duration))s long. Frames at " + sheet.times.map { String(format: "%.1fs", $0) }.joined(separator: ", ") + ", left to right, top to bottom."
            let saved = MediaNotes.note(for: asset.path).map { " Its saved notes: \($0.text) Update them with note_media if you see more." }
                ?? " Save what you see with note_media."
            return [["type": "image", "data": sheet.jpeg.base64EncodedString(), "mimeType": "image/jpeg"], ["type": "text", "text": note + saved]]
        }
    }

    struct NoteMedia: MCPToolBody {
        static let definition = tool("note_media", "Note what's in media", "Saves what you saw in a library item after looking at it, for later edits: what happens and where (times in the file), the people, the place, the light, how steady, and its best and weakest moments. Two or three short lines. list_media hands it back as \"notes\", so it needn't be looked at again. Replaces any note it had; kept on this Mac, never in the project.",
             ["asset_id": str("A library item's id."), "notes": str("What's in it, with times, like \"0-3s girl in a high chair eating noodles; 3-8s close-up, laughing at the camera, best moment 5s; bright kitchen, handheld but steady.\"")],
             required: ["asset_id", "notes"])
        let call: Call

        func run() async throws -> [[String: Any]] {
            let asset = try assetArg(args, p)
            guard let text = (args["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw MCPToolError("Give notes: what's in it, with times.")
            }
            MediaNotes.save(text, for: asset.path, by: client?.name)
            return [["type": "text", "text": "Saved. list_media will show it with \(asset.name)."]]
        }
    }

    struct SearchMedia: MCPToolBody {
        static let definition = tool("search_media", "Search media", "Finds library items by what they show (people, places, things: \"beach\", \"dog\", \"car at night\") and/or what's said in them, with the times in each file. Much quicker than looking at or transcribing each one. Seen and heard on this Mac in the background after import, so a new file may not be searchable yet.",
             ["shows": str("Words for what's in the shot; every word has to match."), "said": str("Words someone says, in order.")], readOnly: true)
        let call: Call

        func run() async throws -> [[String: Any]] {
            let shows = (args["shows"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            let said = (args["said"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !shows.isEmpty || !said.isEmpty else { throw MCPToolError("Give shows and/or said.") }
            let words = shows.split(separator: " ").map(String.init).filter { !["a", "an", "the", "of", "in", "on", "at", "with"].contains($0) }
            var found: [[String: Any]] = []
            var unseen = 0, unheard = 0
            for a in p.assets {
                var hit: [String: Any] = ["asset_id": a.id.uuidString, "name": a.name]
                if !words.isEmpty {
                    let tags = model.media.sceneTags(a.id)
                    if tags == nil, a.kind != .audio { unseen += 1 }
                    guard words.allSatisfy({ w in a.name.lowercased().contains(w) || tags?.shows(w) == true }) else { continue }
                    let matched = words.flatMap { tags?.matching($0) ?? [] }
                    if !matched.isEmpty {
                        hit["shows"] = matched.map { ["tag": $0.name, "times": $0.times.prefix(8).map { round3($0) }] as [String: Any] }
                    }
                }
                if !said.isEmpty {
                    guard a.kind != .image else { continue }
                    guard let t = model.media.transcript(a.id) else { unheard += 1; continue }
                    let places = t.occurrences(said)
                    guard !places.isEmpty else { continue }
                    hit["said"] = places.prefix(10).map { ["start": round3($0.start), "end": round3($0.end), "words": $0.context] as [String: Any] }
                }
                found.append(hit)
            }
            var out: [String: Any] = ["found": found, "times": "Seconds in each file, like source_start."]
            var notes: [String] = []
            if unseen > 0 { notes.append("\(unseen) item\(unseen == 1 ? " hasn't" : "s haven't") been looked through yet") }
            if unheard > 0 { notes.append("\(unheard) haven't been heard yet (get_transcript hears one now)") }
            if !notes.isEmpty { out["note"] = notes.joined(separator: "; ") + "." }
            return json(out)
        }
    }

    struct GetFrame: MCPToolBody {
        static let definition = tool("get_frame", "Get frame", "A picture of the cut at a time (default: the playhead), 640 pixels on its longer side.", ["time": num("Seconds.")], readOnly: true)
        let call: Call

        func run() async throws -> [[String: Any]] {
            guard !p.clips.isEmpty else { throw MCPToolError("The timeline is empty.") }
            let t = (args["time"] as? Double) ?? draft?.playhead ?? model.playhead
            guard let img = await model.snapshot(of: p, at: t), let tiff = img.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw MCPToolError("Couldn't render a frame at \(t)s.")
            }
            return [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"],
                    ["type": "text", "text": "Frame at \(round3(t))s."]]
        }
    }
}
