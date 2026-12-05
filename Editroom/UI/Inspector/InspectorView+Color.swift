import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The Color section.
extension InspectorView {
    @ViewBuilder func colorSection(_ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let grade = clips[0].grade ?? ColorGrade()
        let live: (@escaping (inout ColorGrade) -> Void) -> Void = { body in
            model.live(autoCommit: false) { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) {
                    var g = p.clips[i].grade ?? ColorGrade()
                    // Changing a grade that's off turns it on, so it isn't adjusted blind.
                    g.off = false
                    body(&g)
                    // Kept even untouched: it's on the clip until it's removed.
                    p.clips[i].grade = g
                }
            }
        }
        let once: (@escaping (inout ColorGrade) -> Void) -> Void = { body in
            model.mutate { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) {
                    var g = p.clips[i].grade ?? ColorGrade()
                    g.off = false
                    body(&g)
                    p.clips[i].grade = g
                }
            }
        }
        let done: (Bool) -> Void = { editing in
            if !editing { model.commitLive() }
        }
        let off = clips.contains { $0.grade?.off == true }
        // The eye: the grade off (kept, but not shown or exported) or on again, for every picked clip that has one.
        let toggleOff = {
            model.mutate { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) {
                    guard var g = p.clips[i].grade else { continue }
                    g.off = !off
                    p.clips[i].grade = g
                }
            }
        }
        InspectorSection("Color", menu: SectionMenu(copy: clips.count == 1 ? { model.sectionCopies["Color"] = clips[0] } : nil,
                                                    paste: model.sectionCopies["Color"].flatMap { s in s.grade == nil ? nil : {
                                                        let g = s.grade
                                                        model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].grade = g } }
                                                    } }, copyable: true,
                                                    reset: grade.isNeutral ? nil : { once { $0 = ColorGrade() } }, resettable: true,
                                                    remove: { model.mutate { p in for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].grade = nil } } }),
                         accessory: AnyView(CaptionEye(on: !off, action: toggleOff))) {
            HStack(alignment: .top, spacing: 0) {
                ColorWheel(title: "Shadows", point: grade.shadows, level: grade.shadowsLevel,
                           onChange: { pt in live { $0.shadows = pt } }, onLevel: { v in live { $0.shadowsLevel = v } }, onEnd: { model.commitLive() })
                ColorWheel(title: "Midtones", point: grade.midtones, level: grade.midtonesLevel,
                           onChange: { pt in live { $0.midtones = pt } }, onLevel: { v in live { $0.midtonesLevel = v } }, onEnd: { model.commitLive() })
                ColorWheel(title: "Highlights", point: grade.highlights, level: grade.highlightsLevel,
                           onChange: { pt in live { $0.highlights = pt } }, onLevel: { v in live { $0.highlightsLevel = v } }, onEnd: { model.commitLive() })
            }
            .padding(.vertical, 4)
            ParamRow(icon: .symbol("sun.max"), label: "Exposure", value: grade.exposure, range: ParamSpec.exposure.sliderRange,
                     format: { String(format: "%+.2f", $0) }, onEditing: done,
                     onChange: { v in live { $0.exposure = (v * 100).rounded() / 100 } })
            ParamRow(icon: .symbol("circle.lefthalf.filled"), label: "Contrast", value: grade.contrast, range: ParamSpec.contrast.sliderRange,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in live { $0.contrast = v.rounded() } })
            ParamRow(icon: .symbol("drop"), label: "Saturate", value: grade.saturation, range: ParamSpec.gradeSaturation.sliderRange,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in live { $0.saturation = v.rounded() } })
            ParamRow(icon: .symbol("thermometer.medium"), label: "Temp", value: grade.temperature, range: ParamSpec.temperature.sliderRange,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in live { $0.temperature = v.rounded() } })
            ParamRow(icon: .symbol("eyedropper"), label: "Tint", value: grade.tint, range: ParamSpec.tint.sliderRange,
                     format: { "\(Int($0.rounded()))" }, onEditing: done,
                     onChange: { v in live { $0.tint = v.rounded() } })
            HStack(spacing: 8) {
                Image(systemName: "camera.filters").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 18)
                Text("Look")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                    .frame(width: 52, alignment: .leading)
                MenuField(label: grade.lookLabel, height: 26) {
                    Button("None") { once { $0.look = nil } }
                    Divider()
                    ForEach(BuiltInLook.all, id: \.name) { item in
                        Button(item.name) { once { $0.look = item.name } }
                    }
                    Divider()
                    Button("Load .cube…") {
                        if let path = chooseCube() { once { $0.look = path } }
                    }
                }
            }
            .frame(height: 28)
            if grade.look != nil {
                ParamRow(icon: .symbol("circle.dotted"), label: "Intensity", value: grade.lookIntensity * 100, range: ParamSpec.lookIntensity.sliderRange,
                         format: { "\(Int($0.rounded()))%" }, onEditing: done,
                         onChange: { v in live { $0.lookIntensity = v.rounded() / 100 } })
            }
        }
    }

    private func chooseCube() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.prompt = "Load"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard GradeBaker.cubeFile(url.path) != nil else {
            model.importError = "“\(url.lastPathComponent)” isn't a 3D .cube LUT this app can read."
            return nil
        }
        return url.path
    }
}
