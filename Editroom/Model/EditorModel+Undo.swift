import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Mutation, undo and redo, and rebuilding the player.
extension EditorModel {
    // MARK: Mutation & undo

    /// One undoable change.
    func mutate(_ body: (inout Project) -> Void) {
        commitLive()
        var p = project
        body(&p)
        p.sanitize()
        guard p != project else { return }
        undoStack.append(project)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        redoKnown.removeAll()
        project = p
        didChange()
    }

    /// A change that belongs to the last undo step (Magic's captions on the cut it just made): one Undo takes
    /// back both. With nothing to undo, it's a step of its own.
    func amendLastStep(_ body: (inout Project) -> Void) {
        commitLive()
        guard !undoStack.isEmpty else { return mutate(body) }
        var p = project
        body(&p)
        p.sanitize()
        guard p != project else { return }
        redoStack.removeAll()
        redoKnown.removeAll()
        project = p
        didChange()
    }

    /// Continuous change (drag, slider). Coalesces into a single undo step.
    func live(autoCommit: Bool = true, _ body: (inout Project) -> Void) {
        var p = project
        body(&p)
        guard p != project else { return }
        if liveSnapshot == nil { liveSnapshot = project }
        let gainsChanged = p.audioTracks.count == project.audioTracks.count
            && zip(p.audioTracks, project.audioTracks).contains { $0.gainDB != $1.gainDB }
        project = p
        // Track gain drags take effect immediately on `AudioStream` without waiting for the 30ms rebuild timer.
        if gainsChanged {
            engine.audio.setTrackGains(Dictionary(uniqueKeysWithValues: project.audioTracks.map { ($0.id, Float(dbToLinear($0.gainDB))) }))
        }
        isDirty = true
        setNeedsRebuild()
        liveTimer?.invalidate()
        liveTimer = nil
        if autoCommit {
            liveTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.commitLive() }
            }
        }
    }

    /// Throws away a live change that hasn't been committed: back to how it was, with no undo step.
    func discardLive() {
        liveTimer?.invalidate()
        liveTimer = nil
        guard let snapshot = liveSnapshot else { return }
        liveSnapshot = nil
        project = snapshot
        setNeedsRebuild()
    }

    func commitLive() {
        liveTimer?.invalidate()
        liveTimer = nil
        guard let snapshot = liveSnapshot else { return }
        liveSnapshot = nil
        if snapshot != project {
            undoStack.append(snapshot)
            redoStack.removeAll()
        redoKnown.removeAll()
        }
    }

    func undo() {
        commitLive()
        guard var prev = undoStack.popLast() else { return }
        redoStack.append(project)
        redoKnown.append(Set(prev.assets.map(\.id)))
        // The library isn't undone (imports and relinks stay), except that items a step deleted come back.
        prev.assets = Self.restoring(prev.assets, into: project.assets)
        // Except items whose file was deleted from a linked folder, unless this step's clips use them.
        let usedThen = Set(prev.clips.compactMap(\.assetID))
        prev.assets.removeAll { droppedFromDisk.contains($0.id) && !usedThen.contains($0.id) }
        Self.keepFolders(&prev, from: project, importing: importingFolders)
        // Magic's prompt history isn't undone either.
        prev.magicHistory = project.magicHistory
        project = prev
        didChange()
    }

    /// Linked folders follow the library: those of either version that still hold something are kept.
    private static func keepFolders(_ p: inout Project, from now: Project, importing: Set<UUID>) {
        var folders = now.folders ?? []
        for f in p.folders ?? [] where !folders.contains(where: { $0.id == f.id }) { folders.append(f) }
        p.folders = folders.isEmpty ? nil : folders
        let hidden = Array(Set((p.hiddenMedia ?? []) + (now.hiddenMedia ?? [])))
        p.hiddenMedia = hidden.isEmpty ? nil : hidden
        p.pruneFolders(keeping: importing)
    }

    /// The library now, with any items from `earlier` that are missing put back where they were.
    private static func restoring(_ earlier: [MediaAsset], into now: [MediaAsset]) -> [MediaAsset] {
        let current = Dictionary(now.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let earlierIDs = Set(earlier.map(\.id))
        return earlier.map { current[$0.id] ?? $0 } + now.filter { !earlierIDs.contains($0.id) }
    }

    func redo() {
        commitLive()
        guard var next = redoStack.popLast() else { return }
        let known = redoKnown.popLast() ?? []
        undoStack.append(project)
        // Items the step deleted go again; everything else in the library stays as it is now.
        let deleted = known.subtracting(next.assets.map(\.id))
        next.assets = project.assets.filter { !deleted.contains($0.id) }
        Self.keepFolders(&next, from: project, importing: importingFolders)
        next.magicHistory = project.magicHistory
        project = next
        didChange()
    }

    func didChange() {
        if !captionSelection.isEmpty {
            let ids = Set(captionBlocks.map(\.id))
            let valid = captionSelection.intersection(ids)
            if valid != captionSelection { captionSelection = valid }
        }
        if project.captions == nil { captionsFocused = false }
        // Muting, soloing and track gain are heard at once, not after the rebuild.
        engine.audio.setAudible(Dictionary(uniqueKeysWithValues: project.audioTracks.map { ($0.id, project.isAudible($0)) }))
        engine.audio.setTrackGains(Dictionary(uniqueKeysWithValues: project.audioTracks.map { ($0.id, Float(dbToLinear($0.gainDB))) }))
        let valid = selection.intersection(Set(project.clips.map(\.id)))
        if valid != selection { selection = valid }
        isDirty = true
        // Adding or removing a video track moves the video/audio gap; keep it where it was on screen.
        let above = rowsAbove
        if lastRowsAbove > 0, above != lastRowsAbove {
            setView(scrollY: view.scrollY + above - lastRowsAbove)
        } else {
            clampView()
        }
        setNeedsRebuild()
    }

    func setNeedsRebuild() {
        if isBackground { rebuildOnWake = true; return }
        guard !rebuildPending, !rebuildSuspended else { return }
        rebuildPending = true
        let wait = max(0, 0.03 - (CACurrentMediaTime() - lastRebuild))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.rebuildNow() }
        }
    }

    /// Applies a change waiting to be rebuilt now, so the viewer shows it before anything else moves (a zoom
    /// dot dragged on its graph: the curve first, then the playhead to the dot).
    func flushRebuild() {
        rebuildNow()
    }

    func rebuildNow(refreshPlayer: Bool = true) {
        guard rebuildPending else { return }
        rebuildPending = false
        if isBackground { rebuildOnWake = true; return }
        lastRebuild = CACurrentMediaTime()
        engine.rebuild(project: project, media: media, at: playhead, refresh: refreshPlayer)
        // Defer full-timeline AudioScrubber re-rendering while actively playing so mute/solo/live edits
        // don't spin up a background full-length audio decode competing with playback.
        if audioScrub, !isPlaying { scrubber.prepare(project: project, media: media) }
        if isPlaying && engine.isEmpty { isPlaying = false }
    }
}
