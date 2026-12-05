import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The sections shown for clips and their menus.
extension InspectorView {
    // MARK: Clips

    @ViewBuilder func clipSections(_ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let visual = clips.filter { $0.kind != .audio }
        let audio = clips.filter { $0.kind == .audio }
        let sourced = clips.filter { $0.playsSource }
        let offSpeed = sourced.first.map { abs($0.speed - 1) > 0.001 } ?? false
        let offGain = audio.first.map { abs($0.gainDB) > 0.001 } ?? false

        // What a title or a solid is comes first: its words, or its colour.
        if clips.count == 1, let c = clips.first {
            if c.kind == .text { textSection(c) }
            if c.kind == .solid {
                // Named for the clip, like Text; Fill is its colour, as a row like the others.
                InspectorSection("Solid", menu: sectionMenu("Solid", source: c, targets: [c], apply: { $0.color = $1.color })) {
                    HStack(spacing: 8) {
                        RowIconView(icon: .symbol("paintbrush"))
                            .foregroundStyle(Theme.textDim)
                            .frame(width: 18)
                        Text("Fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.text)
                        Spacer()
                        ColorField(color: c.color) { color in
                            model.live { p in
                                if let i = p.index(of: c.id) { p.clips[i].color = color }
                            }
                        }
                    }
                }
            }
        }

        if sourced.first != nil || audio.first != nil {
            let ramped = sourced.first?.isRamped ?? false
            // Like the other sections: Reset puts the whole section back (speed, ramp and volume).
            InspectorSection("Playback", menu: playbackMenu(sourced: sourced, audio: audio, ids: ids,
                                                            reset: offSpeed || ramped || offGain ? { model.resetPlayback(volume: Set(audio.map(\.id))) } : nil),
                             marked: offSpeed || ramped || offGain) {
                if let first = audio.first {
                    ParamRow(icon: .symbol("speaker.wave.2"), label: "Volume",
                             value: first.gainDB, range: ParamSpec.gainDB.sliderRange, format: formatDB,
                             onEditing: { if !$0 { model.commitLive() } },
                             onChange: { v in
                                 let audioIDs = Set(audio.map(\.id))
                                 model.live(autoCommit: false) { p in
                                     for i in p.clips.indices where audioIDs.contains(p.clips[i].id) { p.clips[i].gainDB = (v * 10).rounded() / 10 }
                                 }
                             })
                }
                if let first = sourced.first {
                    ParamRow(icon: .symbol("clock.arrow.circlepath"), label: "Speed",
                             value: first.speed * 100, range: ParamSpec.speed.sliderRange, logarithmic: true,
                             format: { "\(Int($0.rounded()))%" },
                             onEditing: { began in
                                 if began {
                                     speedOrigin = model.project.clips
                                 } else {
                                     speedOrigin = nil
                                     model.commitLive()
                                 }
                             },
                             onChange: { applySpeed($0 / 100, ids: ids) },
                             inside: AnyView(RampButton(on: ramped) { toggleRamp(first, ids: ids) }))
                    // The ramp, while the clip has one (kept up mid-drag, even if a dot is pulled back out).
                    if ramped || rampOrigin != nil {
                        SpeedRampGraph(clip: first, fps: model.project.fps, onEditing: { began in
                            model.showPlayheadTime = began
                            if began {
                                rampOrigin = model.project.clips
                            } else {
                                rampOrigin = nil
                                model.commitLive()
                                if let back = rampPlayhead {
                                    rampPlayhead = nil
                                    model.endPreview(returningTo: back)
                                } else if !model.isPlaying {
                                    model.endPreview(returningTo: model.playhead)
                                }
                            }
                        }, onChange: { shape, focus in
                            guard let origin = rampOrigin else { return }
                            let sticky = model.sticky
                            model.live(autoCommit: false) { p in
                                p.clips = origin
                                p.setRamp(ids: p.linked(ids), speed: shape.mid, points: (shape.p1, shape.p2, shape.p3, shape.p4),
                                          start: shape.start, end: shape.end, sticky: sticky)
                            }
                            // The playhead and viewer follow the dot being dragged, to show the frame it's on
                            // (never while playing, which would stop playback).
                            if let focus, !model.isPlaying, let c = model.project.clips.first(where: { $0.id == first.id }) {
                                if rampPlayhead == nil { rampPlayhead = model.playhead }
                                model.previewAt(SpeedRampGraph.time(of: focus, in: c))
                            }
                        }, onSet: { shape in
                            let sticky = model.sticky
                            model.mutate { p in
                                p.setRamp(ids: p.linked(ids), speed: shape.mid, points: (shape.p1, shape.p2, shape.p3, shape.p4),
                                          start: shape.start, end: shape.end, sticky: sticky)
                            }
                        })
                        .transition(.opacity)
                    }
                }
            }
        }

        let movable = visual.filter(\.isTransformable)
        if !movable.isEmpty {
            transformSection(movable)
        } else if visual.count == 1, visual[0].kind == .text {
            textTransformSection(visual[0])
        }
        if !visual.isEmpty { transitionSection(visual) }
        if !visual.isEmpty { fadeSection(audio.isEmpty ? "Fade" : "Video fade", visual) }
        if !audio.isEmpty { fadeSection(visual.isEmpty ? "Fade" : "Audio fade", audio) }
        // Only footage is graded: a title's or a solid's colour is set directly.
        let graded = visual.filter { ($0.kind == .video || $0.kind == .image) && $0.grade != nil }
        if !graded.isEmpty { colorSection(graded) }
        // Added effects, then the button to add another: one clip (a video, photo or solid) at a time.
        if !visual.isEmpty, visual.allSatisfy(\.isTransformable) { effectSections(visual) }
        if !audio.isEmpty { voiceIsolationSection(audio) }
    }

    /// Voice Isolation on the picked sound clips that have it: Amount, how much of everything but the voice is taken out
    /// (100% all of it). The first time, the file's sound is split in the background (a spinner by the title); after that
    /// the slider and the eye change only the mix, at once.
    @ViewBuilder private func voiceIsolationSection(_ clips: [Clip]) -> some View {
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        if let c = clips.first(where: { $0.voiceIsolation != nil }), let e = c.voiceIsolation {
            let have = clips.filter { $0.voiceIsolation != nil }
            let ids = Set(have.map(\.id))
            let files = Set(have.compactMap(\.assetID))
            InspectorSection("Voice Isolation", menu: sectionMenu("Voice Isolation", source: have.count == 1 ? c : nil, targets: have, apply: { $0.voiceIsolation = $1.voiceIsolation },
                                                                  resettable: true,
                                                                  reset: e == VoiceIsolation(on: e.on) ? nil : { effect(ids) { $0.voiceIsolation = VoiceIsolation(on: e.on) } },
                                                                  remove: { effect(ids) { $0.voiceIsolation = nil } }),
                             accessory: AnyView(CaptionEye(on: e.on) { effect(ids) { $0.voiceIsolation?.on.toggle() } }),
                             status: AnyView(EnhanceStatus(media: model.media, files: files))) {
                ParamRow(icon: .symbol("waveform"), label: "Amount", value: e.amount, range: ParamSpec.voiceIsolation.sliderRange,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in liveEffect(ids) { $0.voiceIsolation?.amount = v.rounded() } })
                    .opacity(e.on ? 1 : 0.5)
            }
        }
    }

    // MARK: Section menus

    /// Playback's ⋯: its speed and volume, copied from one clip (with its sound) and pasted onto the picked clips. A speed
    /// ramp belongs to its own clip's footage, so the speed is pasted as a steady one; clips change length as with the
    /// Speed field.
    private func playbackMenu(sourced: [Clip], audio: [Clip], ids: Set<UUID>, reset: (() -> Void)?) -> SectionMenu {
        let single = Set(selected.map { $0.linkID ?? $0.id }).count == 1
        let speedFrom = model.sectionCopies["Playback"], volumeFrom = model.sectionCopies["Playback volume"]
        let speedIDs = model.project.unlocked(Set(sourced.map(\.id))), audioIDs = model.project.unlocked(Set(audio.map(\.id)))
        let canPaste = (speedFrom != nil && !speedIDs.isEmpty) || (volumeFrom != nil && !audioIDs.isEmpty)
        return SectionMenu(
            copy: single ? {
                model.sectionCopies["Playback"] = sourced.first
                model.sectionCopies["Playback volume"] = audio.first
            } : nil,
            paste: canPaste ? {
                let sticky = model.sticky
                let group = model.project.linked(speedIDs)
                model.mutate { p in
                    if let s = speedFrom, !group.isEmpty { p.retime(ids: group, sticky: sticky) { $0.speed = s.speed; $0.ramp = nil } }
                    if let v = volumeFrom {
                        for i in p.clips.indices where audioIDs.contains(p.clips[i].id) { p.clips[i].gainDB = v.gainDB }
                    }
                }
            } : nil,
            copyable: true, reset: reset, resettable: true)
    }

    /// A section's ⋯ menu: Copy takes the section's values from `source`; Paste gives `targets` the values copied last
    /// under `key` (as one undo step, unlocked clips only).
    func sectionMenu(_ key: String, source: Clip?, targets: [Clip], apply: @escaping (inout Clip, Clip) -> Void,
                             resettable: Bool = false, reset: (() -> Void)? = nil, remove: (() -> Void)? = nil) -> SectionMenu {
        let ids = model.project.unlocked(Set(targets.map(\.id)))
        return SectionMenu(
            copy: source.map { s in { model.sectionCopies[key] = s } },
            paste: model.sectionCopies[key].flatMap { s in ids.isEmpty ? nil : {
                model.mutate { p in
                    for i in p.clips.indices where ids.contains(p.clips[i].id) { apply(&p.clips[i], s) }
                }
            } },
            copyable: true, reset: reset, resettable: resettable, remove: remove)
    }
}
