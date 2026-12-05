import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Title text, animation, outline, shadow and transform sections.
extension InspectorView {
    @ViewBuilder func textSection(_ c: Clip) -> some View {
        let update: (@escaping (inout TextStyle) -> Void) -> Void = { body in
            model.live { p in
                if let i = p.index(of: c.id) { body(&p.clips[i].text) }
            }
        }
        InspectorSection("Text", menu: sectionMenu("Text", source: c, targets: [c], apply: { t, s in
            t.text.fontName = s.text.fontName; t.text.bold = s.text.bold; t.text.size = s.text.size; t.text.color = s.text.color
            t.text.letterSpacing = s.text.letterSpacing
        })) {
            TitleTextBox(text: Binding(get: { c.text.string }, set: { s in update { $0.string = s } }))
            // Rows like the rest of the Inspector: icon, name, then the control on the right.
            titleRow("Font", icon: "textformat") {
                FontPicker(selection: c.text.fontName) { family in update { $0.fontName = family } }
                    .frame(width: 150)
            }
            titleRow("Weight", icon: "bold") {
                Segments(options: ["Regular", "Bold"], selected: c.text.bold ? 1 : 0) { i in
                    model.mutate { p in if let j = p.index(of: c.id) { p.clips[j].text.bold = i == 1 } }
                }
                .frame(width: 150)
            }
            ParamRow(icon: .symbol("textformat.size"), label: "Size", value: c.text.size, range: ParamSpec.titleSize.sliderRange, logarithmic: true,
                     format: { "\(Int($0.rounded()))" },
                     onEditing: { if !$0 { model.commitLive() } },
                     onChange: { v in update { $0.size = v.rounded() } })
            ParamRow(icon: .symbol("character"), label: "Spacing", value: c.text.letterSpacing ?? 0, range: ParamSpec.letterSpacing.sliderRange,
                     format: { "\(Int($0.rounded()))%" },
                     onEditing: { if !$0 { model.commitLive() } },
                     onChange: { v in update { $0.letterSpacing = v.rounded() } })
            titleColorRow("Color", icon: "paintpalette", color: c.text.color, dim: false) { color in update { $0.color = color } }
        }
        textOutlineSection(c, update: update)
        textShadowSection(c, update: update)
        textAnimationSection(c, update: update)
    }

    /// How a title comes on and goes off. Folded until it's used.
    @ViewBuilder private func textAnimationSection(_ c: Clip, update: @escaping (@escaping (inout TextStyle) -> Void) -> Void) -> some View {
        let a = c.text.animation ?? TitleAnimation()
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout TitleAnimation) -> Void) -> Void = { body in
            model.mutate { p in
                guard let i = p.index(of: c.id) else { return }
                var v = p.clips[i].text.animation ?? TitleAnimation()
                body(&v)
                p.clips[i].text.animation = v.isNone ? nil : v
            }
        }
        let live: (@escaping (inout TitleAnimation) -> Void) -> Void = { body in
            update { s in
                var v = s.animation ?? TitleAnimation()
                body(&v)
                s.animation = v
            }
        }
        InspectorSection("Animation", menu: sectionMenu("Animation", source: c, targets: [c], apply: { $0.text.animation = $1.text.animation },
                                                        remove: a.isNone ? nil : { set { $0 = TitleAnimation() } }),
                         collapsedByDefault: true, marked: !a.isNone) {
            titleRow("In", icon: "arrow.up.right") {
                Picker("", selection: Binding(get: { a.entrance }, set: { v in set { $0.entrance = v } })) {
                    ForEach(TitleAnimation.Entrance.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 150)
            }
            if a.entrance != .none {
                ParamRow(icon: .symbol("timer"), label: "In Time", value: a.inDuration, range: ParamSpec.animationDuration.sliderRange,
                         format: { String(format: "%.1fs", $0) }, onEditing: done,
                         onChange: { v in live { $0.inDuration = (v * 10).rounded() / 10 } })
            }
            titleRow("Out", icon: "arrow.down.right") {
                Picker("", selection: Binding(get: { a.exit }, set: { v in set { $0.exit = v } })) {
                    ForEach(TitleAnimation.Exit.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 150)
            }
            if a.exit != .none {
                ParamRow(icon: .symbol("timer"), label: "Out Time", value: a.outDuration, range: ParamSpec.animationDuration.sliderRange,
                         format: { String(format: "%.1fs", $0) }, onEditing: done,
                         onChange: { v in live { $0.outDuration = (v * 10).rounded() / 10 } })
            }
        }
    }

    /// A title's outline: on or off with its eye, its colour and how wide. Folded until it's used.
    @ViewBuilder private func textOutlineSection(_ c: Clip, update: @escaping (@escaping (inout TextStyle) -> Void) -> Void) -> some View {
        let o = c.text.outline ?? TextOutline(on: false)
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout TextOutline) -> Void) -> Void = { body in
            update { s in
                var v = s.outline ?? TextOutline()
                // Changing it turns it on.
                v.on = true
                body(&v)
                s.outline = v
            }
        }
        InspectorSection("Outline", menu: sectionMenu("Outline", source: c, targets: [c], apply: { $0.text.outline = $1.text.outline }),
                         collapsedByDefault: true, marked: c.text.showsOutline,
                         accessory: AnyView(CaptionEye(on: o.on) {
                             model.mutate { p in
                                 if let i = p.index(of: c.id) {
                                     var v = p.clips[i].text.outline ?? TextOutline(on: false)
                                     v.on.toggle()
                                     p.clips[i].text.outline = v
                                 }
                             }
                         })) {
            titleColorRow("Color", icon: "paintpalette", color: o.color, dim: !o.on) { col in set { $0.color = col } }
            ParamRow(icon: .symbol("lineweight"), label: "Width", value: o.width, range: ParamSpec.outlineWidth.sliderRange,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in set { $0.width = v.rounded() } })
                .opacity(o.on ? 1 : 0.5)
        }
    }

    /// A title's drop shadow: on or off with its eye, its colour, how strong, how soft and how far down.
    @ViewBuilder private func textShadowSection(_ c: Clip, update: @escaping (@escaping (inout TextStyle) -> Void) -> Void) -> some View {
        let sh = c.text.shadow ?? TextShadow(on: false)
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        let set: (@escaping (inout TextShadow) -> Void) -> Void = { body in
            update { s in
                var v = s.shadow ?? TextShadow()
                v.on = true
                body(&v)
                s.shadow = v
            }
        }
        InspectorSection("Shadow", menu: sectionMenu("Shadow", source: c, targets: [c], apply: { $0.text.shadow = $1.text.shadow }),
                         collapsedByDefault: true, marked: c.text.showsShadow,
                         accessory: AnyView(CaptionEye(on: sh.on) {
                             model.mutate { p in
                                 if let i = p.index(of: c.id) {
                                     var v = p.clips[i].text.shadow ?? TextShadow(on: false)
                                     v.on.toggle()
                                     p.clips[i].text.shadow = v
                                 }
                             }
                         })) {
            Group {
                titleColorRow("Color", icon: "paintpalette", color: sh.color, dim: !sh.on) { col in set { $0.color = col } }
                ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Opacity", value: sh.opacity * 100, range: ParamSpec.titleShadowOpacity.sliderRange,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in set { $0.opacity = v.rounded() / 100 } })
                ParamRow(icon: .symbol("aqi.medium"), label: "Blur", value: sh.blur, range: ParamSpec.titleShadowBlur.sliderRange,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in set { $0.blur = v.rounded() } })
                ParamRow(icon: .symbol("arrow.down"), label: "Distance", value: sh.distance, range: ParamSpec.titleShadowDistance.sliderRange,
                         format: { "\(Int($0.rounded()))" }, onEditing: done,
                         onChange: { v in set { $0.distance = v.rounded() } })
            }
            .opacity(sh.on ? 1 : 0.5)
        }
    }

    /// A row in a title's sections: icon, name, then its control on the right.
    func titleRow<Control: View>(_ label: String, icon: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            RowIconView(icon: .symbol(icon))
                .foregroundStyle(Theme.textDim)
                .frame(width: 18)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            control()
        }
    }

    /// A colour row in a title's sections, laid out like the slider rows: icon, name, then the colour well.
    func titleColorRow(_ label: String, icon: String, color: RGBA, dim: Bool, set: @escaping (RGBA) -> Void) -> some View {
        HStack(spacing: 8) {
            RowIconView(icon: .symbol(icon))
                .foregroundStyle(dim ? Theme.textFaint : Theme.textDim)
                .frame(width: 18)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(dim ? Theme.textFaint : Theme.text)
            Spacer()
            ColorField(color: color, onChange: set)
                .dimmedWell(dim)
        }
    }

    /// Position for a text clip, in frame pixels from the centre like other clips. No scale: the
    /// font size does that and keeps the text sharp.
    @ViewBuilder func textTransformSection(_ c: Clip) -> some View {
        let w = Double(model.project.width), h = Double(model.project.height)
        let centred = abs(c.text.x - 0.5) < 1e-6 && abs(c.text.y - 0.5) < 1e-6
        let update: (@escaping (inout TextStyle) -> Void) -> Void = { body in
            model.live(autoCommit: false) { p in
                if let i = p.index(of: c.id) { body(&p.clips[i].text) }
            }
        }
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        InspectorSection("Transform", menu: sectionMenu("Title position", source: c, targets: [c], apply: { t, s in
            t.text.x = s.text.x; t.text.y = s.text.y
        }, resettable: true, reset: centred ? nil : {
            model.mutate { p in
                if let i = p.index(of: c.id) {
                    p.clips[i].text.x = 0.5
                    p.clips[i].text.y = 0.5
                }
            }
        }), collapsedByDefault: true, marked: !centred) {
            ParamRow(icon: .symbol("arrow.left.and.right"), label: "X", value: (c.text.x - 0.5) * w, range: -w / 2...w / 2,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in update { $0.x = 0.5 + v.rounded() / w } })
            ParamRow(icon: .symbol("arrow.up.and.down"), label: "Y", value: (c.text.y - 0.5) * h, range: -h / 2...h / 2,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in update { $0.y = 0.5 + v.rounded() / h } })
        }
    }
}
