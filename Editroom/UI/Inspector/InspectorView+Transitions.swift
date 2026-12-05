import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Transition and fade sections.
extension InspectorView {
    /// Transitions on the cuts either side of a clip: In blends from the clip before, Out into the clip after.
    /// The cuts into and out of the picked clips. With several, a change goes to every such cut (the first one's
    /// settings shown); a clip with nothing touching it on that side is passed over.
    @ViewBuilder func transitionSection(_ clips: [Clip]) -> some View {
        let p = model.project
        // Into each picked clip (from the clip before it), and into the clip after each.
        let ins = clips.compactMap { c in p.previous(touching: c).map { (into: c, from: $0) } }
        var seen = Set<UUID>()
        let outs = clips.compactMap { c in p.next(touching: c).map { (into: $0, from: c) } }.filter { seen.insert($0.into.id).inserted }
        if !ins.isEmpty || !outs.isEmpty {
            let marked = ins.contains { $0.into.transitionIn != nil } || outs.contains { $0.into.transitionIn != nil }
            InspectorSection("Transitions", collapsedByDefault: true, marked: marked) {
                if let first = ins.first { transitionRows("In", cuts: ins, first: first) }
                if let first = outs.first { transitionRows("Out", cuts: outs, first: first) }
            }
        } else if clips.count > 1 {
            InspectorSection("Transitions", collapsedByDefault: true) {
                Text("None of these clips meet another on their track.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
            }
        }
    }

    @ViewBuilder private func transitionRows(_ label: String, cuts: [(into: Clip, from: Clip)], first: (into: Clip, from: Clip)) -> some View {
        let t = first.into.transitionIn
        let ids = model.project.unlocked(Set(cuts.map(\.into.id)))
        HStack(spacing: 8) {
            Image(systemName: label == "In" ? "arrow.right.to.line" : "arrow.right.to.line.compact")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .frame(width: 18)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text)
                .frame(width: 52, alignment: .leading)
            MenuField(label: t?.kind.label ?? "None", height: 26) {
                Button("None") { model.setTransitions(into: ids) { $0 = nil } }
                Divider()
                ForEach(TransitionKind.allCases, id: \.self) { kind in
                    Button(kind.label) {
                        // The first's length for all, or each keeps its own if it has one.
                        let length = t?.duration
                        model.setTransitions(into: ids) { tr in
                            var n = tr ?? Transition()
                            if let length, tr == nil { n.duration = length }
                            n.kind = kind
                            tr = n
                        }
                    }
                }
            }
        }
        .frame(height: 28)
        if let t {
            let span = model.project.transitionSpan(from: first.from, into: first.into)
            let actual = span.map { $0.end - $0.start } ?? 0
            ParamRow(icon: .symbol("timer"), label: "Length", value: t.duration, range: 0.1...5,
                     format: { String(format: "%.2fs", $0) },
                     onEditing: { began in
                         guard !began else { return }
                         model.commitLive()
                         model.makeRoomForTransitions(into: ids)
                     },
                     onChange: { v in
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) && p.clips[i].transitionIn != nil {
                                 p.clips[i].transitionIn?.duration = (v * 100).rounded() / 100
                             }
                         }
                     })
            let short = cuts.count > 1 ? cuts.filter { cut in
                guard let d = cut.into.transitionIn?.duration else { return false }
                let got = model.project.transitionSpan(from: cut.from, into: cut.into).map { $0.end - $0.start } ?? 0
                return got < d - 0.01
            }.count : 0
            if short > 0 {
                Text("\(short) of these \(short == 1 ? "is" : "are") shorter: no more media beyond the cut.")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.leading, 26)
            }
            if cuts.count == 1, actual < t.duration - 0.01 {
                Text(actual > 0 ? String(format: "Shortened to %.2fs: no more media beyond the cut.", actual)
                                : "Needs media beyond the cut to blend; try Dip to Black.")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.leading, 26)
            }
        }
    }

    @ViewBuilder func fadeSection(_ title: String, _ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let first = clips[0]
        let maxFade = max(0.1, min(first.duration, 10))
        InspectorSection(title, menu: sectionMenu(title, source: clips.count == 1 ? first : nil, targets: clips, apply: { t, s in
            // As long as it fits: a fade is never longer than its clip.
            t.fadeIn = min(s.fadeIn, t.duration); t.fadeOut = min(s.fadeOut, t.duration)
            t.fadeInCurve = s.fadeInCurve; t.fadeOutCurve = s.fadeOutCurve
        }, resettable: true, reset: first.fadeIn > 0 || first.fadeOut > 0 ? {
            let ids = Set(clips.map(\.id))
            model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].fadeIn = 0; p.clips[i].fadeOut = 0 } }
        } : nil), collapsedByDefault: true, marked: first.fadeIn > 0 || first.fadeOut > 0) {
            ParamRow(icon: .fadeIn, label: "Fade In",
                     value: first.fadeIn, range: 0...maxFade, format: { String(format: "%.2fs", $0) },
                     onEditing: { if !$0 { model.commitLive() } },
                     onChange: { v in
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 p.clips[i].fadeIn = min(p.snapFrame(v), p.clips[i].duration - p.clips[i].fadeOut)
                             }
                         }
                     },
                     trailing: AnyView(CurveMenu(selection: first.inCurve, rising: true, active: first.fadeIn > 0) { curve in
                         model.mutate { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].fadeInCurve = curve }
                         }
                     }))
            ParamRow(icon: .fadeOut, label: "Fade Out",
                     value: first.fadeOut, range: 0...maxFade, format: { String(format: "%.2fs", $0) },
                     onEditing: { if !$0 { model.commitLive() } },
                     onChange: { v in
                         model.live(autoCommit: false) { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                 p.clips[i].fadeOut = min(p.snapFrame(v), p.clips[i].duration - p.clips[i].fadeIn)
                             }
                         }
                     },
                     trailing: AnyView(CurveMenu(selection: first.outCurve, rising: false, active: first.fadeOut > 0) { curve in
                         model.mutate { p in
                             for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].fadeOutCurve = curve }
                         }
                     }))
        }
    }
}
