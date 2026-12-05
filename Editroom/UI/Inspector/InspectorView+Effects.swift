import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Effect sections and the helpers that apply effects and speed.
extension InspectorView {
    // MARK: Effects

    /// A clip's effect changed while dragging a slider (one undo step when it settles).
    func liveEffect(_ id: UUID, _ body: @escaping (inout Clip) -> Void) {
        model.live(autoCommit: false) { p in if let i = p.index(of: id) { body(&p.clips[i]) } }
    }

    func effect(_ id: UUID, _ body: @escaping (inout Clip) -> Void) {
        model.mutate { p in if let i = p.index(of: id) { body(&p.clips[i]) } }
    }

    /// The same, for every clip in `ids` (one undo step).
    func effect(_ ids: Set<UUID>, _ body: @escaping (inout Clip) -> Void) {
        model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { body(&p.clips[i]) } }
    }

    func liveEffect(_ ids: Set<UUID>, _ body: @escaping (inout Clip) -> Void) {
        model.live(autoCommit: false) { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { body(&p.clips[i]) } }
    }

    /// The added effects' sections, for one clip or several: a section shows when any picked clip has that effect,
    /// shows the first one's values, and a change goes to every picked clip that has it.
    @ViewBuilder func effectSections(_ clips: [Clip]) -> some View {
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        if let c = clips.first(where: { $0.hueSaturation != nil }), let hs = c.hueSaturation {
            let have = clips.filter { $0.hueSaturation != nil }
            let ids = Set(have.map(\.id))
            let shift = hs.shift(hueRange)
            let setShift: (@escaping (inout HueSaturation.Shift) -> Void) -> Void = { body in
                let range = hueRange
                liveEffect(ids) { clip in
                    var v = clip.hueSaturation ?? HueSaturation()
                    var sh = v.shift(range)
                    body(&sh)
                    v.shifts[range] = sh.isZero ? nil : sh
                    clip.hueSaturation = v
                }
            }
            InspectorSection("Hue/Saturation", menu: sectionMenu("Hue/Saturation", source: have.count == 1 ? c : nil, targets: have, apply: { $0.hueSaturation = $1.hueSaturation },
                                                                  resettable: true,
                                                                  reset: hs.isNeutral ? nil : { effect(ids) { $0.hueSaturation?.shifts = [:] } },
                                                                  remove: { effect(ids) { $0.hueSaturation = nil } }),
                             accessory: AnyView(CaptionEye(on: hs.on) { effect(ids) { $0.hueSaturation?.on.toggle() } })) {
                Group {
                    titleRow("Colors", icon: "paintpalette") {
                        MenuField(label: hueRange.label) {
                            ForEach(HueSaturation.Range.allCases, id: \.self) { r in
                                Button(r.label + (hs.shift(r).isZero || r == .master ? "" : "  •")) { hueRange = r }
                            }
                        }
                        .frame(width: 150)
                    }
                    ParamRow(icon: .symbol("swatchpalette"), label: "Hue", value: shift.hue, range: ParamSpec.hue.sliderRange,
                             format: { v in let n = Int(v.rounded()); return (n > 0 ? "+" : "") + "\(n)°" }, onEditing: done,
                             onChange: { v in setShift { $0.hue = v.rounded() } }, labelWidth: 66)
                    ParamRow(icon: .symbol("drop.halffull"), label: "Saturation", value: shift.saturation, range: ParamSpec.hueSaturation.sliderRange,
                             format: { v in let n = Int(v.rounded()); return (n > 0 ? "+" : "") + "\(n)" }, onEditing: done,
                             onChange: { v in setShift { $0.saturation = v.rounded() } }, labelWidth: 66)
                    ParamRow(icon: .symbol("sun.max"), label: "Lightness", value: shift.lightness, range: ParamSpec.lightness.sliderRange,
                             format: { v in let n = Int(v.rounded()); return (n > 0 ? "+" : "") + "\(n)" }, onEditing: done,
                             onChange: { v in setShift { $0.lightness = v.rounded() } }, labelWidth: 66)
                }
                .opacity(hs.on ? 1 : 0.5)
            }
        }
        if let c = clips.first(where: { $0.levels != nil }), let lv = c.levels {
            let have = clips.filter { $0.levels != nil }
            let ids = Set(have.map(\.id))
            InspectorSection("Levels", menu: sectionMenu("Levels", source: have.count == 1 ? c : nil, targets: have, apply: { $0.levels = $1.levels },
                                                          resettable: true,
                                                          reset: lv.isNeutral ? nil : { effect(ids) { $0.levels?.black = 0; $0.levels?.white = 255; $0.levels?.midtones = nil } },
                                                          remove: { effect(ids) { $0.levels = nil } }),
                             accessory: AnyView(CaptionEye(on: lv.on) { effect(ids) { $0.levels?.on.toggle() } })) {
                Group {
                    LevelsHistogram(model: model, clip: c, black: lv.black, white: lv.white, mid: lv.midPoint,
                                    onChange: { black, white in
                                        liveEffect(ids) { clip in
                                            let top = clip.levels?.white ?? 255, bottom = clip.levels?.black ?? 0
                                            if let black { clip.levels?.black = min(black, top - 1) }
                                            if let white { clip.levels?.white = max(white, bottom + 1) }
                                        }
                                    },
                                    onMid: { x in
                                        // Read against the clip shown; every picked clip gets the same midtones.
                                        let g = lv.midtones(at: x.rounded())
                                        liveEffect(ids) { $0.levels?.midtones = g }
                                    },
                                    onEnd: { done(false) })
                    ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Black", value: lv.black, range: ParamSpec.levelsBlack.sliderRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { clip in let top = clip.levels?.white ?? 255; clip.levels?.black = min(v.rounded(), top - 1) } },
                             labelWidth: 66)
                    // Where the middle line is, on the same 0...255 scale as Black and White: halfway leaves the midtones,
                    // nearer black brightens them, nearer white darkens them. It keeps a little inside both.
                    ParamRow(icon: .symbol("circle.bottomhalf.filled"), label: "Midtones", value: lv.midPoint, range: lv.midRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in
                                 let g = lv.midtones(at: v.rounded())
                                 liveEffect(ids) { $0.levels?.midtones = g }
                             },
                             labelWidth: 66)
                    ParamRow(icon: .symbol("sun.max"), label: "White", value: lv.white, range: ParamSpec.levelsWhite.sliderRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { clip in let bottom = clip.levels?.black ?? 0; clip.levels?.white = max(v.rounded(), bottom + 1) } },
                             labelWidth: 66)
                }
                .opacity(lv.on ? 1 : 0.5)
            }
        }
        if let c = clips.first(where: { $0.mask != nil }), let m = c.mask {
            let have = clips.filter { $0.mask != nil }
            let ids = Set(have.map(\.id))
            InspectorSection("Mask", menu: sectionMenu("Mask", source: have.count == 1 ? c : nil, targets: have, apply: { $0.mask = $1.mask },
                                                        resettable: true,
                                                        reset: m == ClipMask(on: m.on) ? nil : { effect(ids) { $0.mask = ClipMask(on: m.on) } },
                                                        remove: { effect(ids) { $0.mask = nil } }),
                             accessory: AnyView(CaptionEye(on: m.on) { effect(ids) { $0.mask?.on.toggle() } })) {
                Group {
                    ParamRow(icon: .symbol("square.dashed"), label: "Corners", value: m.corners, range: ParamSpec.maskCorners.sliderRange,
                             format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.mask?.corners = v.rounded() } })
                    ParamRow(icon: .symbol("aqi.medium"), label: "Feather", value: m.feather, range: ParamSpec.maskFeather.sliderRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.mask?.feather = v.rounded() } })
                    ParamRow(icon: .symbol("shadow"), label: "Shadow", value: m.shadow ?? 0, range: ParamSpec.maskShadow.sliderRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.mask?.shadow = v.rounded() } })
                }
                .opacity(m.on ? 1 : 0.5)
            }
        }
        if let c = clips.first(where: { $0.greenScreen != nil }), let k = c.greenScreen {
            let have = clips.filter { $0.greenScreen != nil }
            let ids = Set(have.map(\.id))
            InspectorSection("Green Screen", menu: sectionMenu("Green Screen", source: have.count == 1 ? c : nil, targets: have, apply: { $0.greenScreen = $1.greenScreen },
                                                                resettable: true,
                                                                reset: k == ChromaKey(on: k.on) ? nil : { effect(ids) { $0.greenScreen = ChromaKey(on: k.on) } },
                                                                remove: { effect(ids) { $0.greenScreen = nil } }),
                             accessory: AnyView(CaptionEye(on: k.on) { effect(ids) { $0.greenScreen?.on.toggle() } })) {
                Group {
                    titleRow("Screen", icon: "rectangle.inset.filled") {
                        Segments(options: ["Green", "Blue"], selected: k.blue ? 1 : 0) { i in effect(ids) { $0.greenScreen?.blue = i == 1 } }
                            .frame(width: 150)
                    }
                    ParamRow(icon: .symbol("slider.horizontal.3"), label: "Amount", value: k.threshold, range: ParamSpec.keyThreshold.sliderRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.greenScreen?.threshold = v.rounded() } })
                    ParamRow(icon: .symbol("aqi.medium"), label: "Feather", value: k.feather, range: ParamSpec.keyFeather.sliderRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.greenScreen?.feather = v.rounded() } })
                }
                .opacity(k.on ? 1 : 0.5)
            }
        }
        if let c = clips.first(where: { $0.backgroundFill != nil }), let f = c.backgroundFill {
            let have = clips.filter { $0.backgroundFill != nil }
            let ids = Set(have.map(\.id))
            InspectorSection("Background Fill", menu: sectionMenu("Background Fill", source: have.count == 1 ? c : nil, targets: have, apply: { $0.backgroundFill = $1.backgroundFill },
                                                                   resettable: true,
                                                                   reset: f == BackgroundFill(on: f.on) ? nil : { effect(ids) { $0.backgroundFill = BackgroundFill(on: f.on) } },
                                                                   remove: { effect(ids) { $0.backgroundFill = nil } }),
                             accessory: AnyView(CaptionEye(on: f.on) { effect(ids) { $0.backgroundFill?.on.toggle() } })) {
                Group {
                    ParamRow(icon: .symbol("aqi.medium"), label: "Blur", value: f.blur, range: ParamSpec.fillBlur.sliderRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.backgroundFill?.blur = v.rounded() } })
                    ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Dim", value: f.dim, range: ParamSpec.fillDim.sliderRange,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.backgroundFill?.dim = v.rounded() } })
                }
                .opacity(f.on ? 1 : 0.5)
            }
        }
        if let c = clips.first(where: { $0.blur != nil }), let b = c.blur {
            let have = clips.filter { $0.blur != nil }
            let ids = Set(have.map(\.id))
            InspectorSection("Blur", menu: sectionMenu("Blur", source: have.count == 1 ? c : nil, targets: have, apply: { $0.blur = $1.blur },
                                                        resettable: true,
                                                        reset: b == ClipBlur(on: b.on) ? nil : { effect(ids) { $0.blur = ClipBlur(on: b.on) } },
                                                        remove: { effect(ids) { $0.blur = nil } }),
                             accessory: AnyView(CaptionEye(on: b.on) { effect(ids) { $0.blur?.on.toggle() } })) {
                ParamRow(icon: .symbol("aqi.medium"), label: "Amount", value: b.amount, range: ParamSpec.blurAmount.sliderRange,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in liveEffect(ids) { $0.blur?.amount = v.rounded() } })
                    .opacity(b.on ? 1 : 0.5)
            }
        }
        if let c = clips.first(where: { $0.dropShadow != nil }), let sh = c.dropShadow {
            let have = clips.filter { $0.dropShadow != nil }
            let ids = Set(have.map(\.id))
            InspectorSection("Drop Shadow", menu: sectionMenu("Drop Shadow", source: have.count == 1 ? c : nil, targets: have, apply: { $0.dropShadow = $1.dropShadow },
                                                               remove: { effect(ids) { $0.dropShadow = nil } }),
                             accessory: AnyView(CaptionEye(on: sh.on) { effect(ids) { $0.dropShadow?.on.toggle() } })) {
                Group {
                    titleColorRow("Color", icon: "paintpalette", color: sh.color, dim: !sh.on) { col in liveEffect(ids) { $0.dropShadow?.color = col } }
                    ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Opacity", value: sh.opacity * 100, range: 0...100,
                             format: { "\(Int($0.rounded()))%" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.dropShadow?.opacity = v.rounded() / 100 } })
                    ParamRow(icon: .symbol("aqi.medium"), label: "Blur", value: sh.blur, range: 0...120,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.dropShadow?.blur = v.rounded() } })
                    ParamRow(icon: .symbol("arrow.down"), label: "Distance", value: sh.distance, range: 0...120,
                             format: { "\(Int($0.rounded()))" }, onEditing: done,
                             onChange: { v in liveEffect(ids) { $0.dropShadow?.distance = v.rounded() } })
                    // A shadow shows on what's under the clip: full frame, there's nothing.
                    if c.mask == nil, c.transform.map({ $0.scale >= 0.999 && $0.zoom == nil }) ?? true {
                        Text("Shows once the clip is smaller than the frame (Transform) or masked.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .opacity(sh.on ? 1 : 0.5)
            }
        }
    }

    /// The + at the top right: the effects this clip hasn't got, and ones copied from another clip to paste onto it.
    /// The + at the top right, for one clip or several: each effect is added to the picked clips that haven't got it,
    /// and an effect copied from a clip is pasted onto them (added where there's none, its values replacing the
    /// clip's own where there is), as one undo step.
    func addEffectButton(_ clips: [Clip], sound: [Clip] = []) -> AddEffectButton {
        let ids = model.project.unlocked(Set((clips + sound).map(\.id)))
        let voices = sound.filter { ids.contains($0.id) }
        let targets = clips.filter { ids.contains($0.id) }
        let footage = targets.filter { $0.kind == .video || $0.kind == .image }
        let several = targets.count > 1
        /// Adds (or pastes) on the clips `which` picks, as one step.
        func each(_ which: [Clip], _ body: @escaping (inout Clip) -> Void) -> () -> Void {
            let ids = Set(which.map(\.id))
            return { model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { body(&p.clips[i]) } } }
        }
        func add(_ which: [Clip], lacking: (Clip) -> Bool, _ body: @escaping (inout Clip) -> Void) -> (() -> Void)? {
            let missing = which.filter(lacking)
            return missing.isEmpty ? nil : each(missing, body)
        }
        /// Paste is offered for one clip that hasn't got the effect, or for several (all of them get it).
        func paste<V>(_ title: String, _ value: V?, _ which: [Clip], lacking: (Clip) -> Bool,
                      _ body: @escaping (inout Clip, V) -> Void) -> (String, () -> Void)? {
            guard let value, !which.isEmpty, several || which.contains(where: lacking) else { return nil }
            // The sections it brings, open and in view (Paste Grade: Color, Hue/Saturation and Levels).
            let section = String(title.dropFirst("Paste ".count))
            let opens = section == "Grade" ? ["Color", "Hue/Saturation", "Levels"] : [section]
            let apply = each(which) { body(&$0, value) }
            return (title, {
                opens.forEach(InspectorSectionState.open)
                apply()
                reveal = opens[0]
            })
        }
        let copiedGrade = model.copiedGrade.flatMap { $0.isEmpty ? nil : $0 }
        /// Added open (however it was left last time there was one), then scrolled to.
        func shown(_ title: String, _ f: (() -> Void)?) -> (() -> Void)? {
            f.map { f in {
                InspectorSectionState.open(title)
                f()
                reveal = title
            } }
        }
        return AddEffectButton(
            grade: shown("Color", add(footage, lacking: { $0.grade == nil }) { $0.grade = ColorGrade() }),
            hueSaturation: shown("Hue/Saturation", add(footage, lacking: { $0.hueSaturation == nil }) { $0.hueSaturation = HueSaturation() }.map { f in { hueRange = .master; f() } }),
            levels: shown("Levels", add(footage, lacking: { $0.levels == nil }) { $0.levels = LevelsAdjust() }),
            mask: shown("Mask", add(targets, lacking: { $0.mask == nil }) { $0.mask = ClipMask() }),
            greenScreen: shown("Green Screen", add(footage, lacking: { $0.greenScreen == nil }) { $0.greenScreen = ChromaKey() }),
            backgroundFill: shown("Background Fill", add(footage, lacking: { $0.backgroundFill == nil }) { $0.backgroundFill = BackgroundFill() }),
            blur: shown("Blur", add(footage, lacking: { $0.blur == nil }) { $0.blur = ClipBlur() }),
            voiceIsolation: shown("Voice Isolation", add(voices, lacking: { $0.voiceIsolation == nil }) { $0.voiceIsolation = VoiceIsolation() }),
            pastes: [paste("Paste Grade", copiedGrade, footage, lacking: { $0.grade == nil && $0.hueSaturation == nil && $0.levels == nil }) { c, v in
                         c.grade = v.color; c.hueSaturation = v.hueSaturation; c.levels = v.levels },
                     paste("Paste Hue/Saturation", model.sectionCopies["Hue/Saturation"]?.hueSaturation, footage,
                           lacking: { $0.hueSaturation == nil }) { c, v in c.hueSaturation = v },
                     paste("Paste Levels", model.sectionCopies["Levels"]?.levels, footage, lacking: { $0.levels == nil }) { c, v in c.levels = v },
                     paste("Paste Mask", model.sectionCopies["Mask"]?.mask, targets, lacking: { $0.mask == nil }) { c, v in c.mask = v },
                     paste("Paste Green Screen", model.sectionCopies["Green Screen"]?.greenScreen, footage,
                           lacking: { $0.greenScreen == nil }) { c, v in c.greenScreen = v },
                     paste("Paste Background Fill", model.sectionCopies["Background Fill"]?.backgroundFill, footage,
                           lacking: { $0.backgroundFill == nil }) { c, v in c.backgroundFill = v },
                     paste("Paste Blur", model.sectionCopies["Blur"]?.blur, footage, lacking: { $0.blur == nil }) { c, v in c.blur = v },
                     paste("Paste Voice Isolation", model.sectionCopies["Voice Isolation"]?.voiceIsolation, voices,
                           lacking: { $0.voiceIsolation == nil }) { c, v in c.voiceIsolation = v }].compactMap { $0 })
    }

    /// The ramp button: on, a starter ramp (100%, easing into the speed in the middle of the clip,
    /// back to 100%; a dip to 50% if the speed is 100%); off, the ramp goes and the speed stays.
    func toggleRamp(_ clip: Clip, ids: Set<UUID>) {
        let group = model.project.linked(ids)
        let sticky = model.sticky
        if clip.isRamped {
            model.mutate { p in p.retime(ids: group, sticky: sticky) { $0.ramp = nil } }
        } else {
            let mid = abs(clip.speed - 1) < 0.001 ? 0.5 : clip.speed
            // A new ramp always starts as In (easing into the speed); the graph switches it to In/Out.
            let points = (0.3, 0.6, 1.0, 1.0)
            model.mutate { p in p.setRamp(ids: group, speed: mid, points: points, start: 1, end: 1, sticky: sticky) }
        }
    }

    func applySpeed(_ speed: Double, ids: Set<UUID>) {
        guard let origin = speedOrigin else {
            model.setSpeed(speed)
            return
        }
        // Always derive from the clips as they were when the drag began, so rounding never accumulates.
        model.live(autoCommit: false) { p in
            p.clips = origin
            p.setSpeed(ids: p.linked(ids), speed: speed, sticky: model.sticky)
        }
    }
}
