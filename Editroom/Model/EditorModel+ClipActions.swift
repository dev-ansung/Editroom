import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Levels, transitions, tracks, sequence settings and what the Clip menu can do.
extension EditorModel {
    /// Sets every selected audio clip (or every audio clip, with none selected) to the same typical
    /// level, so quiet and loud recordings sit together. Clips without a waveform yet are left alone.
    func evenOutLevels() {
        let chosen = project.clips.filter { selection.contains($0.id) && $0.kind == .audio }
        let clips = (chosen.isEmpty ? project.clips.filter { $0.kind == .audio } : chosen).filter { !project.isLocked($0.trackID) }
        let gains = levelGains(of: clips)
        guard !gains.isEmpty else { return }
        mutate { p in
            for i in p.clips.indices {
                if let g = gains[p.clips[i].id] { p.clips[i].gainDB = g.clamped(to: -24...12) }
            }
        }
    }

    /// The clip gain that brings each audio clip to the same typical level, measured from its waveform
    /// (clips with no sound, or no waveform yet, are left out), clamped to the gain range.
    /// - Plain: every clip to -20 dB.
    /// - `matchOutput`: so they read the same on the output meters, each track's gain counted. The level
    ///   they meet at is the middle of where they play now, so the whole mix stays about as loud and each
    ///   clip moves as little as it can; none is turned up past 1 dB under full scale.
    func levelGains(of clips: [Clip], matchOutput: Bool = false) -> [UUID: Double] {
        var measured: [(clip: Clip, level: Double, peak: Double, track: Double)] = []
        for c in clips {
            guard let level = AudioLevels.envelopeDB(c, media: media) else { continue }
            let track = matchOutput ? project.track(c.trackID)?.gainDB ?? 0 : 0
            measured.append((c, level, AudioLevels.peakDB(c, media: media) ?? level, track))
        }
        guard !measured.isEmpty else { return [:] }
        let target: Double
        if matchOutput {
            let outputs = measured.map { $0.level + $0.clip.gainDB + $0.track }.sorted()
            let n = outputs.count
            target = n % 2 == 1 ? outputs[n / 2] : (outputs[n / 2 - 1] + outputs[n / 2]) / 2
        } else {
            target = -20
        }
        var gains: [UUID: Double] = [:]
        for m in measured {
            var g = target - m.level - m.track
            if matchOutput { g = min(g, -1 - m.peak - m.track) }
            gains[m.clip.id] = ((g * 10).rounded() / 10).clamped(to: -24...12)
        }
        return gains
    }

    /// Turns one audio track down while another has sound (music under a voice); nil stops it.
    func duck(_ track: UUID, under voice: UUID?, amount: Double? = nil) {
        mutate { p in
            p.updateTrack(track) { t in
                t.duckUnder = voice
                if let amount { t.duckDB = amount }
            }
        }
    }

    /// Sets (or with nil removes) the transition into a clip from the one before it.
    /// A change to the transition into each of several clips (unlocked ones), as one step.
    func setTransitions(into ids: Set<UUID>, _ change: @escaping (inout Transition?) -> Void) {
        let ids = project.unlocked(ids)
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) { change(&p.clips[i].transitionIn) }
            p.makeRoomForTransitions(into: ids)
        }
    }

    func setTransition(into id: UUID, _ transition: Transition?) {
        mutate { p in
            if let i = p.index(of: id) { p.clips[i].transitionIn = transition }
            p.makeRoomForTransitions(into: [id])
        }
    }

    /// After a transition's length is dragged: room made for it where there isn't enough footage.
    func makeRoomForTransitions(into ids: Set<UUID>) {
        let ids = project.unlocked(ids)
        var p = project
        p.makeRoomForTransitions(into: ids)
        guard p != project else { return }
        mutate { $0.makeRoomForTransitions(into: ids) }
    }

    /// Puts a dissolve on the cut nearest the playhead, looking at selected clips first.
    /// A dissolve on the picked clips' cut nearest the playhead (either end of a picked clip).
    func addTransitionAtPlayhead() {
        guard let best = dissolveTarget else { return }
        setTransition(into: best.id, best.transitionIn ?? Transition())
    }

    private var dissolveTarget: Clip? {
        let cuts = project.clips.filter { c in
            c.kind != .audio && !project.isLocked(c.trackID) && project.previous(touching: c) != nil
        }
        let selected = cuts.filter { c in
            selection.contains(c.id) || project.previous(touching: c).map { selection.contains($0.id) } ?? false
        }
        return selected.min(by: { abs($0.start - playhead) < abs($1.start - playhead) })
    }

    // MARK: What the Clip menu can do with what's picked

    var canAddDissolve: Bool { dissolveTarget != nil }
    var canDuplicate: Bool { !selectedForCopy.isEmpty }
    var canReverse: Bool { project.clips.contains { selection.contains($0.id) && $0.playsSource && !project.isLocked($0.trackID) } }
    var canFreezeFrame: Bool { freezeTarget != nil }
    var canDeleteSelected: Bool { !selection.isEmpty || !mediaSelection.isEmpty || !folderSelection.isEmpty || !incomingSelection.isEmpty || !captionSelection.isEmpty }
    /// Picked clips with sound to caption (or captions to remove).
    var canCaption: Bool { Transcripts.available && !project.captionTargets(selection).isEmpty }

    /// The Playback section back as it was: 100% with no ramp, and these clips' volume at 0 dB.
    func resetPlayback(volume: Set<UUID>) {
        let ids = project.linked(selection)
        let sticky = self.sticky
        mutate { p in
            p.retime(ids: ids, sticky: sticky) { c in
                c.speed = 1
                c.ramp = nil
            }
            for i in p.clips.indices where volume.contains(p.clips[i].id) { p.clips[i].gainDB = 0 }
        }
    }

    func setSpeed(_ speed: Double) {
        let ids = project.linked(selection)
        let sticky = self.sticky
        mutate { $0.setSpeed(ids: ids, speed: speed, sticky: sticky) }
    }

    func addTrack(_ kind: TrackKind) {
        mutate { p in _ = p.addTrack(kind) }
    }

    func removeTrack(_ id: UUID) {
        mutate { $0.removeTrack(id) }
    }

    func setSequence(width: Int, height: Int) {
        mutate { p in
            p.width = width
            p.height = height
            p.settingsLocked = true
        }
    }

    /// The video a "match sequence" command would use: the selected clip's, if it's a video clip.
    var matchableAsset: MediaAsset? {
        guard let clip = project.clips.first(where: { selection.contains($0.id) && $0.kind == .video }),
              let asset = project.asset(clip.assetID ?? UUID()), asset.width > 0 else { return nil }
        return asset
    }

    /// Whether the sequence already has a video's frame size and rate.
    func sequenceMatches(_ asset: MediaAsset) -> Bool {
        asset.width == project.width && asset.height == project.height && Self.standardFPS(asset.fps) == project.fps
    }

    /// Sets the sequence's frame size and rate to a video's (an undoable edit).
    func matchSequence(to asset: MediaAsset) {
        guard asset.kind == .video, asset.width > 0, asset.height > 0 else { return }
        // Frame size and rate only: HDR is picked by hand (Dynamic range), never by matching an iPhone clip.
        mutate { p in
            p.width = asset.width
            p.height = asset.height
            p.fps = Self.standardFPS(asset.fps)
            p.settingsLocked = true
        }
    }

    /// The sequence in HDR (HLG) or SDR (Rec.709), an undoable edit.
    func setHDR(_ on: Bool) {
        guard project.isHDR != on else { return }
        mutate { p in
            p.hdr = on ? true : nil
            p.settingsLocked = true
        }
    }

    func setFPS(_ fps: Double) {
        mutate { p in
            p.fps = fps
            p.settingsLocked = true
        }
    }
}
