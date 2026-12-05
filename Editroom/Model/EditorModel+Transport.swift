import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Transport, markers, in/out points and scrubbing.
extension EditorModel {
    // MARK: Transport

    func tick() {
        lastTick = CACurrentMediaTime()
        if startOnTick {
            startOnTick = false
            if isPlaying { engine.play(from: playhead) }
        }
        if isPlaying {
            let dur = project.duration
            let span = project.playRange ?? (0, dur)
            // Looping: the engine starts over on its own, with no pause, once it's ready to.
            engine.loopSpan = loop && dur > 0 ? span : nil
            engine.serviceLoop()
            playhead = engine.takeWrap() && loop ? span.start : min(engine.currentTime, max(engine.duration, 0))
            // Within a frame of the end, or stopped by the player: start over when looping (with a
            // seek, when the engine isn't ready to loop by itself yet).
            if loop, !engine.loopsItself, span.end > 0, playhead >= span.end - 1 / project.fps || !engine.isPlaying {
                playhead = span.start
                engine.seek(to: span.start)
                engine.play()
            }
        } else if engine.loopSpan != nil {
            engine.loopSpan = nil
        }
        clock.update(time: playhead, fps: project.fps)
        // While scrubbing with sound, the meters show what's being heard.
        if !isPlaying, let s = lastScrubSound, CACurrentMediaTime() - s.at < AudioScrubber.snippet + 0.05 {
            meters.update(project: project, media: media, time: s.time, playing: true, quickRelease: true)
        } else {
            meters.update(project: project, media: media, time: playhead, playing: isPlaying)
        }
        for handler in tickHandlers { handler() }
    }

    /// Shows just the viewer, full screen, or goes back to the editor.
    func toggleViewerFullScreen() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        viewerOnly.toggle()
        if viewerOnly { ViewerScreen.enter(window) } else { ViewerScreen.exit(window) }
        // The viewer is rebuilt in its new place; give it a frame to show while paused.
        if !isPlaying {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                self.engine.seek(to: self.playhead)
            }
        }
    }

    /// What Loop repeats: the in/out range when there is one, otherwise the whole timeline.
    var loopSpan: (start: Double, end: Double) {
        project.playRange ?? (0, project.duration)
    }

    // MARK: Markers and in/out

    /// Adds a marker at the playhead, or opens the one already there.
    func addMarker() {
        let t = project.snapFrame(playhead)
        if let here = project.markerList.first(where: { abs($0.time - t) < 0.5 / project.fps }) {
            editingMarker = here.id
            return
        }
        let m = Marker(time: t, name: "Marker \((project.markers?.count ?? 0) + 1)")
        mutate { p in p.markers = (p.markers ?? []) + [m] }
    }

    func updateMarker(_ id: UUID, _ change: (inout Marker) -> Void) {
        mutate { p in
            guard let i = p.markers?.firstIndex(where: { $0.id == id }) else { return }
            change(&p.markers![i])
        }
    }

    /// While dragging a flag: one undo step for the whole drag.
    func updateMarkerLive(_ id: UUID, _ change: (inout Marker) -> Void) {
        live(autoCommit: false) { p in
            guard let i = p.markers?.firstIndex(where: { $0.id == id }) else { return }
            change(&p.markers![i])
        }
    }

    /// Typing a marker's name: one undo step per pause in typing.
    func renameMarker(_ id: UUID, to name: String) {
        live { p in
            guard let i = p.markers?.firstIndex(where: { $0.id == id }) else { return }
            p.markers![i].name = name
        }
    }

    func setRangeEdgeLive(isIn: Bool, to t: Double) {
        live(autoCommit: false) { p in
            if isIn { p.inPoint = t } else { p.outPoint = t }
        }
    }

    func deleteMarker(_ id: UUID) {
        if editingMarker == id { editingMarker = nil }
        mutate { p in
            p.markers?.removeAll { $0.id == id }
            if p.markers?.isEmpty == true { p.markers = nil }
        }
    }

    /// Removes every marker (one undo step).
    func clearMarkers() {
        guard !(project.markers ?? []).isEmpty else { return }
        editingMarker = nil
        mutate { p in p.markers = nil }
    }

    func setInPoint() {
        let t = project.snapFrame(playhead)
        mutate { p in
            p.inPoint = t
            if let o = p.outPoint, o <= t { p.outPoint = nil }
        }
    }

    func setOutPoint() {
        let t = project.snapFrame(playhead)
        mutate { p in
            p.outPoint = t
            if let i = p.inPoint, i >= t { p.inPoint = nil }
        }
    }

    func clearRange() {
        guard project.inPoint != nil || project.outPoint != nil else { return }
        mutate { p in p.inPoint = nil; p.outPoint = nil }
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    /// Shows the frame at a time without moving the playhead; nil goes back to the playhead's frame.
    func skim(to t: Double?) {
        guard let t else {
            if skimTime != nil {
                skimTime = nil
                if !isPlaying { engine.seek(to: playhead) }
            }
            return
        }
        guard skimming, !isPlaying, project.duration > 0 else { return }
        let time = min(max(0, project.snapFrame(t)), project.duration)
        guard time != skimTime else { return }
        skimTime = time
        if !engine.showScrubFrame(at: time, cache: media.scrubCache) {
            engine.seek(to: time, fast: true)
        }
        settleSoon()
        scrubSound(at: time)
    }

    /// Space while skimming plays from where the skimmer is (the default, as in Final Cut), or from the
    /// playhead. Set in Settings > Shortcuts, under Play / Pause.
    static let playFromSkimmerKey = "playFromSkimmer"

    func play() {
        sourcePreview.clear()
        if let s = skimTime {
            if UserDefaults.standard.object(forKey: Self.playFromSkimmerKey) as? Bool ?? true {
                playhead = s
            } else {
                // The viewer was showing the skimmed frame: back to the playhead to play from there.
                engine.seek(to: playhead)
            }
        }
        skimTime = nil
        settleWork?.cancel()
        engine.endScrubFrames()
        guard project.duration > 0 else { return }
        rebuildNow()
        guard !engine.isEmpty else { return }
        let span = loopSpan
        if playhead >= project.duration - 1 / project.fps || (loop && project.playRange != nil && (playhead < span.start || playhead >= span.end - 1 / project.fps)) {
            playhead = span.start
            engine.seek(to: span.start)
        }
        // Looping: the start is made ready to follow the end right away.
        engine.loopSpan = loop ? span : nil
        // The window is on screen but the viewer hasn't drawn for a moment (it's only just starting): playing starts
        // on its next frame instead of now. Hidden behind another app, it plays at once, as before.
        let onScreen = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix("main") == true && $0.occlusionState.contains(.visible) }
        if onScreen, CACurrentMediaTime() - lastTick > 0.1 {
            startOnTick = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.startOnTick, self.isPlaying else { return }
                self.startOnTick = false
                self.engine.play(from: self.playhead)
            }
        } else {
            engine.play(from: playhead)
        }
        isPlaying = true
    }

    func pause() {
        guard isPlaying else { return }
        startOnTick = false
        engine.pause()
        engine.loopSpan = nil
        isPlaying = false
        let raw = engine.currentTime
        playhead = project.snapFrame(raw)
        // Skip a redundant exact seek when the viewer is already showing the paused frame — avoids flushing
        // the hardware decoder and re-decoding from the previous keyframe on large 4K long-GOP files.
        if abs(engine.shownTime - playhead) > 1.5 / max(project.fps, 1) || engine.seekInFlight {
            engine.seek(to: playhead)
        } else {
            engine.setPausedTime(playhead)
        }
        if audioScrub { scrubber.prepare(project: project, media: media) }
    }

    func seek(to time: Double) {
        sourcePreview.clear()
        skimTime = nil
        settleWork?.cancel()
        engine.endScrubFrames()
        if isPlaying {
            engine.pause()
            isPlaying = false
        }
        playhead = max(0, project.snapFrame(time))
        engine.seek(to: playhead)
    }

    /// Moving the playhead by dragging it: the viewer keeps up with the nearest frame it can show at
    /// once, and the exact frame follows when the drag rests for a moment or stops.
    func scrub(to time: Double) {
        sourcePreview.clear()
        skimTime = nil
        if isPlaying {
            engine.pause()
            isPlaying = false
        }
        playhead = max(0, project.snapFrame(time))
        // A frame from the made-ahead ones at once if they're there; the player's own seek otherwise.
        if !engine.showScrubFrame(at: playhead, cache: media.scrubCache) {
            engine.endScrubFrames()
            engine.seek(to: playhead, fast: true)
        } else {
            // Prime audio directly at the scrubbed playhead so pressing Play right after scrubbing is already ready.
            engine.scheduleAudioPrime(at: playhead, delay: 0.035)
        }
        settleSoon()
    }

    /// Live-previews a paused edit at `time` (used while dragging keyframe/ramp graph dots): refreshes
    /// `engine.instruction` without kicking off a competing `AVPlayer` seek, and keeps the viewer on a
    /// single rendering pipeline throughout the drag so slow drags never flicker between two values.
    func previewAt(_ time: Double) {
        skimTime = nil
        settleWork?.cancel()
        guard !isPlaying else { return }
        let target = max(0, project.snapFrame(time))
        let moved = abs(target - playhead) > 1e-6
        playhead = target
        rebuildNow(refreshPlayer: false)
        if !engine.showScrubFrame(at: playhead, cache: media.scrubCache) {
            engine.endScrubFrames()
            engine.seek(to: playhead, fast: moved)
        }
    }

    /// Ends a live keyframe/ramp drag and snaps the viewer back to `time` immediately via `ScrubCache`
    /// while the exact `AVPlayer` frame settles seamlessly in the background.
    func endPreview(returningTo time: Double) {
        skimTime = nil
        settleWork?.cancel()
        guard !isPlaying else { return }
        playhead = max(0, project.snapFrame(time))
        rebuildNow(refreshPlayer: false)
        if engine.showScrubFrame(at: playhead, cache: media.scrubCache) {
            engine.settleAfterScrub(to: playhead)
        } else {
            engine.endScrubFrames()
            engine.seek(to: playhead)
        }
    }

    /// The exact frame once scrubbing or skimming rests (the playhead's, or the skimmer's).
    private func settleSoon() {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPlaying else { return }
            self.engine.endScrubFrames()
            self.engine.seek(to: self.skimTime ?? self.playhead)
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
    }

    func step(frames: Int) {
        seek(to: playhead + Double(frames) / project.fps)
    }

    func jumpToEdit(forward: Bool) {
        let points = project.editPoints
        let eps = 0.5 / project.fps
        if forward {
            if let t = points.first(where: { $0 > playhead + eps }) { seek(to: t) }
        } else {
            if let t = points.last(where: { $0 < playhead - eps }) { seek(to: t) }
        }
    }
}
