import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Adding clips, editing commands, zoom and axis moves, freeze frame, reverse and gaps.
extension EditorModel {
    // MARK: Adding clips

    func payloadDuration(_ payload: DragPayload) -> Double {
        if case .asset(let id) = payload, let a = project.asset(id), a.kind != .image {
            return max(1 / project.fps, floor(a.duration * project.fps + 1e-6) / project.fps)
        }
        return 5
    }

    /// Builds the clip (or linked video + audio pair) a payload produces.
    func makeClips(_ payload: DragPayload, at start: Double, videoTrack: UUID, audioTrack: UUID) -> [Clip] {
        let dur = payloadDuration(payload)
        switch payload {
        case .solid:
            return [Clip(trackID: videoTrack, kind: .solid, start: start, duration: dur)]
        case .text:
            return [Clip(trackID: videoTrack, kind: .text, start: start, duration: dur)]
        case .asset(let id):
            guard let a = project.asset(id) else { return [] }
            switch a.kind {
            case .image:
                return [Clip(trackID: videoTrack, kind: .image, assetID: id, start: start, duration: dur)]
            case .audio:
                return [Clip(trackID: audioTrack, kind: .audio, assetID: id, start: start, duration: dur)]
            case .video:
                var v = Clip(trackID: videoTrack, kind: .video, assetID: id, start: start, duration: dur)
                guard a.hasAudio else { return [v] }
                let link = UUID()
                v.linkID = link
                var au = Clip(trackID: audioTrack, kind: .audio, assetID: id, start: start, duration: dur)
                au.linkID = link
                return [v, au]
            }
        }
    }

    func insert(_ clips: [Clip]) {
        guard !clips.isEmpty else { return }
        let ids = Set(clips.map(\.id))
        mutate { p in
            p.clips.append(contentsOf: clips)
            p.materializeTokens()
            p.resolveOverlaps(keeping: ids)
        }
        selection = ids
    }

    func addAtPlayhead(_ payload: DragPayload) {
        let dur = payloadDuration(payload)
        // Text and solids never cover anything: the first open video track at the playhead, or else
        // the first gap after it.
        if payload == .text || payload == .solid {
            if let spot = project.firstFreeVideoSpot(from: playhead, duration: dur) {
                insert(makeClips(payload, at: spot.start, videoTrack: spot.track, audioTrack: project.audioTracks.first?.id ?? TrackToken.newAudio))
            } else {
                insert(makeClips(payload, at: playhead, videoTrack: TrackToken.newVideo, audioTrack: TrackToken.newAudio))
            }
            return
        }
        let start = playhead
        let v = project.freeTrack(.video, start: start, duration: dur) ?? TrackToken.newVideo
        let a = project.freeTrack(.audio, start: start, duration: dur) ?? TrackToken.newAudio
        insert(makeClips(payload, at: start, videoTrack: v, audioTrack: a))
    }

    static let frameRates: [Double] = [23.976, 24, 25, 29.97, 30, 50, 59.94, 60, 100, 119.88, 120]

    static func standardFPS(_ fps: Double) -> Double {
        guard fps > 1 else { return 30 }
        return frameRates.min { abs($0 - fps) < abs($1 - fps) } ?? 30
    }

    // MARK: Editing commands

    func deleteSelection(ripple: Bool = false) {
        if selection.isEmpty, !captionSelection.isEmpty { return deleteSelectedCaptions() }
        guard !selection.isEmpty else { return }
        let ids = project.unlocked(project.linked(selection))
        guard !ids.isEmpty else { return }
        mutate { $0.remove(ids: ids, ripple: ripple) }
    }

    func splitAtPlayhead() {
        let t = playhead
        let under = project.clips.filter { $0.start < t && $0.end > t }
        let selected = under.filter { selection.contains($0.id) }
        let targets = project.unlocked(project.linked(Set((selected.isEmpty ? under : selected).map(\.id))))
        guard !targets.isEmpty else { return }
        mutate { p in _ = p.split(ids: targets, at: t) }
    }

    /// Ripple Trim (Q and W, as in Premiere): takes out the clip under the playhead from its start up to the
    /// playhead (`head`), or from the playhead to its end, and closes the gap. With clips under the playhead
    /// selected, only their tracks (and their linked audio or video) change; otherwise every track does, so
    /// music and other layers stay in sync. After a head trim the playhead lands on the new edit.
    func rippleTrim(head: Bool) {
        // While playing, trim where it's playing now and carry on playing afterwards.
        let wasPlaying = isPlaying
        pause()
        guard let (a, b, tracks) = rippleTrimRange(head: head) else {
            if wasPlaying { play() }
            return
        }
        mutate { $0.rippleRemove(from: a, to: b, tracks: tracks) }
        if head { seek(to: a) }
        if wasPlaying { play() }
    }

    var canRippleTrim: Bool { rippleTrimRange(head: true) != nil || rippleTrimRange(head: false) != nil }

    private func rippleTrimRange(head: Bool) -> (Double, Double, Set<UUID>)? {
        let t = playhead
        let p = project
        let under = p.clips.filter { $0.start < t && $0.end > t && !p.isLocked($0.trackID) }
        let selected = under.filter { selection.contains($0.id) }
        let tracks: Set<UUID>
        if selected.isEmpty {
            tracks = Set((p.videoTracks + p.audioTracks).map(\.id))
        } else {
            let ids = p.linked(Set(selected.map(\.id)))
            tracks = Set(p.clips.filter { ids.contains($0.id) }.map(\.trackID))
        }
        let edges = under.filter { tracks.contains($0.trackID) }
        guard !edges.isEmpty else { return nil }
        // The nearest edit before (or after) the playhead on those tracks.
        let range = head ? (edges.map(\.start).max()!, t) : (t, edges.map(\.end).min()!)
        guard range.1 - range.0 >= 0.5 / p.fps else { return nil }
        return (range.0, range.1, tracks.filter { !p.isLocked($0) })
    }

    // MARK: Zoom

    /// The zoom button on Scale: on, the clip moves between the full frame and its Scale over its length
    /// (zoomed to 200% if it was at 100%); off, its Scale stays as a plain size.
    func toggleZoom(_ id: UUID) {
        guard let c = project.clip(id), c.isTransformable else { return }
        if c.transform?.zoom != nil {
            mutate { p in
                guard let i = p.index(of: id) else { return }
                p.clips[i].transform?.zoom = nil
                if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
            }
            return
        }
        mutate { p in
            guard let i = p.index(of: id) else { return }
            var t = p.clips[i].transform ?? ClipTransform()
            if t.scale <= 1.01 { t.scale = 2 }
            t.zoom = .starter(ZoomMove.newMode, length: p.clips[i].duration)
            p.clips[i].transform = t
        }
        showZoomed(id)
    }

    /// Moves the playhead to where a zooming clip is all the way in, so its framing can be set on the
    /// picture it zooms into. Leaves it if it's there already, and never while playing.
    /// Scale's diamond with several clips picked: a zoom on for all of them (each fitted to its own length), or off
    /// for all when they all have one, as one step.
    func toggleZoom(_ ids: [UUID]) {
        guard ids.count > 1 else { if let id = ids.first { toggleZoom(id) }; return }
        let clips = ids.compactMap { project.clip($0) }.filter(\.isTransformable)
        let allOn = clips.allSatisfy { $0.transform?.zoom != nil }
        let set = Set(clips.map(\.id))
        mutate { p in
            for i in p.clips.indices where set.contains(p.clips[i].id) {
                if allOn {
                    p.clips[i].transform?.zoom = nil
                    if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
                } else if p.clips[i].transform?.zoom == nil {
                    var t = p.clips[i].transform ?? ClipTransform()
                    if t.scale <= 1.01 { t.scale = 2 }
                    t.zoom = .starter(ZoomMove.newMode, length: p.clips[i].duration)
                    p.clips[i].transform = t
                }
            }
        }
    }

    enum TransformAxis { case x, y }

    /// X or Y's diamond: turns an animated move on for one or several clips (each fitted to its own length),
    /// or off when they all have one, as one undo step. Keeps any existing offset untouched when non-zero;
    /// when centered (0), nudges the target slightly so the curve immediately shows a visible move.
    func toggleAxisMove(_ axis: TransformAxis, _ ids: [UUID]) {
        let clips = ids.compactMap { project.clip($0) }.filter(\.isTransformable)
        guard !clips.isEmpty else { return }
        let has: (Clip) -> Bool = { axis == .x ? $0.transform?.xMove != nil : $0.transform?.yMove != nil }
        let allOn = clips.allSatisfy(has)
        let set = Set(clips.map(\.id))
        mutate { p in
            for i in p.clips.indices where set.contains(p.clips[i].id) {
                if allOn {
                    if axis == .x { p.clips[i].transform?.xMove = nil } else { p.clips[i].transform?.yMove = nil }
                    if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
                } else if !has(p.clips[i]) {
                    var t = p.clips[i].transform ?? ClipTransform()
                    let cur = axis == .x ? t.x : t.y
                    let reach = t.axisReach
                    // Centered clips get a modest starter offset so turning the keyframe on shows a clear ramp;
                    // already-positioned clips move from 0 to their current offset losslessly.
                    if abs(cur) < 1e-4, reach > 1e-4 {
                        let nudge = t.fills ? -min(0.25, reach * 0.5) : min(0.25, reach * 0.5)
                        if axis == .x { t.x = nudge } else { t.y = nudge }
                    }
                    let move = AxisMove.starter(ZoomMove.newMode, from: 0, length: p.clips[i].duration)
                    if axis == .x { t.xMove = move } else { t.yMove = move }
                    p.clips[i].transform = t
                }
            }
        }
        if !allOn, clips.count == 1 { showAxisTarget(clips[0].id, axis: axis) }
    }

    func showAxisTarget(_ id: UUID, axis: TransformAxis) {
        guard !isPlaying, let c = project.clip(id) else { return }
        let move = axis == .x ? c.transform?.xMove : c.transform?.yMove
        guard let move else {
            if c.transform?.zoom != nil { showZoomed(id) }
            return
        }
        let u = playhead - c.start
        if u >= 0, u < c.duration, move.amount(at: u) > 0.999 { return }
        seek(to: c.start + move.targetTime(length: c.duration))
    }

    func showZoomed(_ id: UUID) {
        guard !isPlaying, let c = project.clip(id), let z = c.transform?.zoom else { return }
        let u = playhead - c.start
        if u >= 0, u < c.duration, z.amount(at: u) > 0.999 { return }
        seek(to: c.start + z.zoomedTime(length: c.duration))
    }

    func split(clip id: UUID, at t: Double) {
        let targets = project.linked([id])
        mutate { p in _ = p.split(ids: targets, at: t) }
    }

    func detachAudio() {
        let ids = selection
        mutate { $0.unlink(ids: ids) }
    }

    var selectionIsLinked: Bool {
        project.clips.contains { selection.contains($0.id) && $0.linkID != nil }
    }

    func selectAll() {
        selection = Set(project.clips.map(\.id))
        // Even when every clip was already picked (so the selection didn't change): Media lets go.
        clearMediaPicks()
        // The timeline has the keys now (out of the Media search, say), so Delete reaches the clips.
        if let timeline = TimelineCanvas.current, let window = timeline.window { window.makeFirstResponder(timeline) }
    }

    // MARK: Freeze frame

    /// Holds the frame under the playhead for two seconds: the clip splits there, a freeze frame goes
    /// in, and everything after it on the clip's tracks moves along to make room.
    /// The picked video clip under the playhead, which Freeze Frame holds.
    var freezeTarget: Clip? {
        let t = project.snapFrame(playhead)
        return project.clips.first { selection.contains($0.id) && $0.kind == .video && !$0.isFreeze && !project.isLocked($0.trackID) && t >= $0.start && t < $0.end }
    }

    func freezeFrame(seconds hold: Double = 2) {
        let t = project.snapFrame(playhead)
        guard let c = freezeTarget else { return }
        let made = UUID()
        mutate { p in p.insertFreeze(of: c, at: t, hold: hold, id: made) }
        if project.clip(made) != nil { selection = [made] }
    }

    // MARK: Reverse

    /// Plays the selected clip (and its linked audio) backwards, straight away and at any length:
    /// the picture is read backwards from the original file as it plays, and the sound is reversed
    /// once per file in the background (a fraction of a second for most). Reversing again plays
    /// it forwards.
    func reverseSelection() {
        guard let c = project.clips.first(where: { selection.contains($0.id) && $0.playsSource && !project.isLocked($0.trackID) }) else { return }
        let group = project.unlocked(project.linked([c.id]))

        // Older projects reversed into a copy of the file: point back at the original footage.
        if c.reversedFrom != nil {
            mutate { p in
                for i in p.clips.indices where group.contains(p.clips[i].id) {
                    guard let from = p.clips[i].reversedFrom else { continue }
                    p.clips[i].assetID = from.assetID
                    p.clips[i].sourceStart = from.sourceStart
                    p.clips[i].reversedFrom = nil
                }
            }
            return
        }

        let backwards = !c.playsBackwards
        for m in project.clips where group.contains(m.id) && m.kind == .audio && backwards {
            if let id = m.assetID { media.prepareReversedAudio(id) }
        }
        mutate { p in p.setReversed(group, backwards: backwards) }
    }

    // MARK: Gaps

    func deleteGap(on track: UUID, at t: Double) {
        guard let g = project.gap(on: track, at: t) else { return }
        mutate { $0.pullLeft(on: track, from: g.end, by: g.end - g.start) }
    }

    /// Closes the gaps on the selected clips' tracks, or on every track with nothing selected.
    func closeAllGaps(on tracks: [UUID]? = nil) {
        let chosen = tracks ?? {
            let selected = Set(project.clips.filter { selection.contains($0.id) }.map(\.trackID))
            return selected.isEmpty ? (project.videoTracks + project.audioTracks).map(\.id) : Array(selected)
        }()
        mutate { p in for t in chosen { p.closeAllGaps(on: t) } }
    }
}
