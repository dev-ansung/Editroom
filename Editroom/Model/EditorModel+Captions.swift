import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Captions.
extension EditorModel {
    // MARK: Captions

    /// The captions as they show: each captioned clip's words, in short phrases where they're said.
    var captionBlocks: [CaptionBlock] {
        guard project.captions != nil else { return [] }
        var h = Hasher()
        h.combine(project.captionedClips)
        h.combine(project.captionFixes)
        h.combine(transcriptVersion)
        // Which of their files have loaded: a project just opened has none yet, and its captions come in as they do.
        for c in project.captionedClips { h.combine(c.assetID.map { media.soundURL($0) != nil } ?? false) }
        let key = h.finalize()
        if let c = captionCache, c.key == key { return c.blocks }
        let blocks = CaptionLayout.blocks(project) { media.transcript($0.id) }
        captionCache = (key, blocks)
        return blocks
    }

    /// Clips that will have captions once what's said in them has been heard.
    var captionsWaiting: Bool {
        project.captionedClips.contains { c in
            guard let id = c.assetID, let url = media.soundURL(id) else { return false }
            let state = Transcripts.shared.state(for: url)
            return state == .waiting || state == .working
        }
    }

    /// Clip › Add Captions: the picked clips' speech, or with nothing picked, every clip of people
    /// talking (sound from video files, and voiceover tracks). Their transcripts are made first if needed.
    /// Returns how many clips were captioned.
    @discardableResult
    func addCaptions(to ids: Set<UUID>? = nil) -> Int {
        let picked = ids ?? selection
        // Everything picked (⌘A), or nothing: everyone talking, not the music.
        let everything = picked.isEmpty || picked.isSuperset(of: Set(project.clips.map(\.id)))
        let targets = project.unlocked(everything ? project.defaultCaptionTargets : project.captionTargets(picked))
        guard !targets.isEmpty else { return 0 }
        for c in project.clips where targets.contains(c.id) {
            if let id = c.assetID, let url = media.soundURL(id) { Transcripts.shared.make(url, soon: true) }
        }
        mutate { $0.addCaptions(targets) }
        return targets.count
    }

    /// Clip › Add Captions, or Remove Captions when the picked clips have them.
    var captionsMenuTitle: String { !selection.isEmpty && hasCaptions(selection) ? "Remove Captions" : "Add Captions" }

    func captionsFromMenu() {
        if !selection.isEmpty, hasCaptions(selection) { return removeCaptions() }
        guard addCaptions() == 0 else { return }
        let alert = EditroomAlert()
        alert.messageText = "Nothing to caption"
        alert.informativeText = selection.isEmpty
            ? "Captions come from what's said in clips of people talking. Add some to the timeline, or pick a clip with sound."
            : "The picked clips have no sound to caption."
        alert.runModal()
    }

    /// Takes captions off the picked clips (and what's linked to them).
    func removeCaptions(from ids: Set<UUID>? = nil) {
        let targets = project.captionTargets(ids ?? selection)
        guard !targets.isEmpty else { return }
        mutate { $0.removeCaptions(targets) }
    }

    func removeCaptionTrack() {
        captionSelection = []
        mutate { $0.removeCaptionTrack() }
    }

    /// Whether any of these clips (or what's linked to them) have captions.
    func hasCaptions(_ ids: Set<UUID>) -> Bool {
        let targets = project.captionTargets(ids)
        return project.clips.contains { targets.contains($0.id) && $0.captioned == true }
    }

    /// Picks captions on the caption track (clips are let go).
    func selectCaptions(_ ids: Set<String>) {
        if !selection.isEmpty { selection = [] }
        captionSelection = ids
        captionsFocused = false
    }

    /// Clicking elsewhere on the timeline lets go of captions.
    func releaseCaptions() {
        if !captionSelection.isEmpty { captionSelection = [] }
        if captionsFocused { captionsFocused = false }
    }

    /// The caption track's header: shows the caption style in the inspector.
    func focusCaptions() {
        if !selection.isEmpty { selection = [] }
        captionSelection = []
        captionsFocused = true
    }

    /// Leaves the picked captions' words out (the speech isn't touched).
    func deleteSelectedCaptions() {
        let picked = captionBlocks.filter { captionSelection.contains($0.id) }
        guard !picked.isEmpty else { return }
        captionSelection = []
        mutate { p in for b in picked { p.setCaptionText(b, to: "") } }
    }

    func setCaptionText(_ block: CaptionBlock, to text: String) {
        mutate { $0.setCaptionText(block, to: text) }
    }

    /// A caption's words as they're typed, shown at once; one undo step when typing ends (commitLive),
    /// or put back with discardLive. Empty text waits for more typing rather than removing the caption.
    func typeCaptionText(_ block: CaptionBlock, _ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        live(autoCommit: false) { $0.setCaptionText(block, to: text) }
    }

    func setCaptionsHidden(_ hidden: Bool) {
        mutate { $0.captions?.hidden = hidden }
    }

    /// Style changes; `live` for a slider being dragged.
    /// `settles`: a live change that becomes an undo step by itself once it stops (colour wells).
    func setCaptionStyle(live: Bool = false, settles: Bool = false, _ change: (inout CaptionStyle) -> Void) {
        guard project.captions != nil else { return }
        if live {
            self.live(autoCommit: settles) { p in if p.captions != nil { change(&p.captions!.style) } }
        } else {
            mutate { p in if p.captions != nil { change(&p.captions!.style) } }
        }
    }
}
