import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Copy, paste and duplicate for properties, grades and clips.
extension EditorModel {
    // MARK: Copy, paste, duplicate

    // MARK: Copy and paste properties

    /// The picked clip to copy from: one clip (a video and its own sound count as one).
    private var propertiesSource: (picture: Clip?, sound: Clip?)? {
        let picked = project.clips.filter { selection.contains($0.id) }
        guard Set(picked.map { $0.linkID ?? $0.id }).count == 1, let first = picked.first else { return nil }
        let picture = picked.first { $0.kind != .audio }
        let sound = picked.first { $0.kind == .audio } ?? (picture == nil ? first : nil)
        return (picture, sound)
    }

    var canCopyProperties: Bool { propertiesSource != nil }
    var canPasteProperties: Bool { copiedProperties != nil && !project.unlocked(selection).isEmpty }

    func copyProperties() {
        guard let s = propertiesSource else { return }
        copiedProperties = s
    }

    /// Everything about how a clip looks and sounds onto every picked clip it fits, as one undo step: Transform, Color,
    /// Hue/Saturation, Levels, Mask, Green Screen, fades and volume. Not speed (it would change lengths) or transitions.
    func pasteProperties() {
        guard let copied = copiedProperties else { return }
        let ids = project.unlocked(selection)
        guard !ids.isEmpty else { return }
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                var c = p.clips[i]
                if c.kind == .audio {
                    guard let s = copied.sound else { continue }
                    c.gainDB = s.gainDB
                    c.fadeIn = min(s.fadeIn, c.duration); c.fadeOut = min(s.fadeOut, c.duration)
                    c.fadeInCurve = s.fadeInCurve; c.fadeOutCurve = s.fadeOutCurve
                    c.voiceIsolation = s.voiceIsolation
                } else if let s = copied.picture {
                    c.fadeIn = min(s.fadeIn, c.duration); c.fadeOut = min(s.fadeOut, c.duration)
                    c.fadeInCurve = s.fadeInCurve; c.fadeOutCurve = s.fadeOutCurve
                    if c.isTransformable, s.isTransformable {
                        c.transform = s.transform?.retimed(.scaled(from: s.duration, to: c.duration))
                        c.mask = s.mask
                    }
                    let footage = c.kind == .video || c.kind == .image
                    if footage, s.kind == .video || s.kind == .image {
                        c.grade = s.grade
                        c.hueSaturation = s.hueSaturation
                        c.levels = s.levels
                        c.greenScreen = s.greenScreen
                        c.backgroundFill = s.backgroundFill
                        c.blur = s.blur
                    }
                }
                p.clips[i] = c
            }
        }
    }

    /// The picked clips that have anything to reset, or an effect to remove.
    var canResetProperties: Bool {
        project.clips.contains { c in
            selection.contains(c.id) && (c.transform.map { !$0.isIdentity } ?? false || c.fadeIn > 0 || c.fadeOut > 0
                || c.gainDB != 0 || c.grade.map { !$0.isNeutral } ?? false || c.hueSaturation.map { !$0.isNeutral } ?? false
                || c.levels.map { !$0.isNeutral } ?? false || c.mask.map { $0 != ClipMask() } ?? false
                || c.greenScreen.map { $0 != ChromaKey() } ?? false || c.backgroundFill.map { $0 != BackgroundFill(on: $0.on) } ?? false
                || c.blur.map { $0 != ClipBlur(on: $0.on) } ?? false || c.voiceIsolation.map { $0 != VoiceIsolation(on: $0.on) } ?? false)
        }
    }
    var canRemoveEffects: Bool {
        project.clips.contains { c in
            selection.contains(c.id) && (c.grade != nil || c.hueSaturation != nil || c.levels != nil || c.mask != nil
                || c.greenScreen != nil || c.backgroundFill != nil || c.blur != nil || c.dropShadow != nil || c.voiceIsolation != nil)
        }
    }

    /// Every picked clip back to how a new one starts, keeping the effects it has (at their starting values).
    func resetProperties() {
        let ids = project.unlocked(selection)
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                var c = p.clips[i]
                c.transform = nil
                c.fadeIn = 0; c.fadeOut = 0
                c.gainDB = 0
                if c.grade != nil { c.grade = ColorGrade() }
                if c.hueSaturation != nil { c.hueSaturation = HueSaturation() }
                if c.levels != nil { c.levels = LevelsAdjust() }
                if c.mask != nil { c.mask = ClipMask() }
                if c.greenScreen != nil { c.greenScreen = ChromaKey() }
                if c.backgroundFill != nil { c.backgroundFill = BackgroundFill() }
                if c.blur != nil { c.blur = ClipBlur() }
                if c.voiceIsolation != nil { c.voiceIsolation = VoiceIsolation() }
                p.clips[i] = c
            }
        }
    }

    func removeEffects() {
        let ids = project.unlocked(selection)
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                p.clips[i].grade = nil
                p.clips[i].hueSaturation = nil
                p.clips[i].levels = nil
                p.clips[i].mask = nil
                p.clips[i].greenScreen = nil
                p.clips[i].backgroundFill = nil
                p.clips[i].blur = nil
                p.clips[i].dropShadow = nil
                p.clips[i].voiceIsolation = nil
            }
        }
    }

    /// Copied clips, shared by every open project so they can be pasted into another tab.
    struct Clipboard {
        /// Times measured from the earliest of them.
        var clips: [Clip] = []
        /// The media they play, so a project that hasn't got it can add it.
        var assets: [MediaAsset] = []
        /// Each clip's track by its place (V1 is 0), for pasting into another project.
        var trackIndex: [UUID: Int] = [:]
        /// The project they came from (its editor), where tracks are matched by id.
        weak var source: EditorModel?
    }
    static var clipboard = Clipboard()
    var clipboard: [Clip] { Self.clipboard.clips }

    // MARK: Copy and paste grade

    /// A clip's grade: its Color, Hue/Saturation and Levels together (what "Graded" on the timeline means).
    struct GradeCopy: Equatable {
        var color: ColorGrade?
        var hueSaturation: HueSaturation?
        var levels: LevelsAdjust?
        var isEmpty: Bool { color == nil && hueSaturation == nil && levels == nil }
    }

    /// Selected clips that take a colour grade (video and photos: not sound, titles or solids), on unlocked tracks.
    private var gradableSelection: [Clip] {
        let ids = project.unlocked(selection)
        return project.clips.filter { ids.contains($0.id) && ($0.kind == .video || $0.kind == .image) }
    }

    var canCopyGrade: Bool { gradableSelection.count == 1 }
    var canPasteGrade: Bool { copiedGrade != nil && !gradableSelection.isEmpty }

    /// Copies the selected clip's grade: its Color (look, adjustments, wheels), Hue/Saturation and Levels.
    func copyGrade() {
        guard let clip = gradableSelection.first else { return }
        copiedGrade = GradeCopy(color: clip.grade, hueSaturation: clip.hueSaturation, levels: clip.levels)
    }

    /// Gives every selected clip the copied grade, replacing theirs, as one undoable edit.
    func pasteGrade() {
        guard let copied = copiedGrade else { return }
        let ids = Set(gradableSelection.map(\.id))
        guard !ids.isEmpty else { return }
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                p.clips[i].grade = copied.color
                p.clips[i].hueSaturation = copied.hueSaturation
                p.clips[i].levels = copied.levels
            }
        }
    }

    var selectedForCopy: [Clip] {
        let ids = project.unlocked(project.linked(selection))
        return project.clips.filter { ids.contains($0.id) }
    }

    func copySelection() {
        let clips = selectedForCopy
        guard let t0 = clips.map(\.start).min() else { return }
        let used = Set(clips.compactMap(\.assetID) + clips.compactMap { $0.reversedFrom?.assetID })
        var index: [UUID: Int] = [:]
        for c in clips { index[c.id] = project.trackIndex(c.trackID, kind: c.kind.trackKind) }
        Self.clipboard = Clipboard(clips: clips.map { c in var c = c; c.start -= t0; return c },
                                   assets: project.assets.filter { used.contains($0.id) },
                                   trackIndex: index, source: self)
    }

    func cutSelection() {
        copySelection()
        deleteSelection()
    }

    /// Pastes at the playhead, on the same tracks, over whatever is there (like Premiere), and moves
    /// the playhead to the end of what was pasted.
    func paste() {
        let board = Self.clipboard
        guard !board.clips.isEmpty else { return }
        if board.source === self {
            let copies = placed(board.clips, at: playhead)
            insert(copies)
            if let end = copies.map(\.end).max() { seek(to: end) }
            return
        }
        // From another project: its media is found here by file, or added to Media (the same files on disk),
        // and its clips go on the tracks in the same places.
        commitLive()
        var map: [UUID: UUID] = [:]
        var added: [MediaAsset] = []
        for a in board.assets {
            if let here = project.assets.first(where: { $0.id == a.id || $0.path == a.path }) {
                map[a.id] = here.id
            } else {
                added.append(a)
                map[a.id] = a.id
            }
        }
        let clips = board.clips.map { original -> Clip in
            var c = original
            if let id = c.assetID { c.assetID = map[id] ?? id }
            if let r = c.reversedFrom { c.reversedFrom?.assetID = map[r.assetID] ?? r.assetID }
            let kind = c.kind.trackKind
            let tracks = project.tracks(kind)
            if let i = board.trackIndex[original.id], i < tracks.count, !tracks[i].locked {
                c.trackID = tracks[i].id
            } else {
                c.trackID = kind == .video ? TrackToken.newVideo : TrackToken.newAudio
            }
            return c
        }
        let copies = placed(clips, at: playhead)
        let ids = Set(copies.map(\.id))
        mutate { p in
            p.assets.append(contentsOf: added)
            p.clips.append(contentsOf: copies)
            p.materializeTokens()
            p.resolveOverlaps(keeping: ids)
        }
        selection = ids
        if let end = copies.map(\.end).max() { seek(to: end) }
        if !added.isEmpty {
            media.expect(added)
            Task {
                _ = await media.restore(added)
                objectWillChange.send()
                setNeedsRebuild()
            }
        }
    }

    /// Puts a copy of the selection straight after it, on the same tracks.
    func duplicateSelection() {
        let clips = selectedForCopy
        guard let t0 = clips.map(\.start).min(), let t1 = clips.map(\.end).max() else { return }
        insert(placed(clips.map { c in var c = c; c.start -= t0; return c }, at: t1))
    }

    /// Fresh copies of clips (times relative to 0) placed at a time, with new ids and links kept
    /// between the copies. Copies whose track has gone or is locked land on an open track of their kind.
    func placed(_ clips: [Clip], at t: Double) -> [Clip] {
        var links: [UUID: UUID] = [:]
        return clips.map { original in
            var c = original
            c.id = UUID()
            if let l = c.linkID {
                if links[l] == nil { links[l] = UUID() }
                c.linkID = links[l]
            }
            c.start += t
            let token = c.trackID == TrackToken.newVideo || c.trackID == TrackToken.newAudio
            if !token, project.track(c.trackID) == nil || project.isLocked(c.trackID) {
                let kind = c.kind.trackKind
                c.trackID = project.tracks(kind).first { !$0.locked }?.id ?? (kind == .video ? TrackToken.newVideo : TrackToken.newAudio)
            }
            return c
        }
    }
}
