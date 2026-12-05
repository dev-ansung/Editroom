import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct InspectorView: View {
    static let width: CGFloat = 320

    @ObservedObject var model: EditorModel
    /// For saying when the speech language can't be heard (the captions section).
    @ObservedObject var transcripts = Transcripts.shared
    @State var speedOrigin: [Clip]?
    /// Which colours Hue/Saturation's sliders change (Master: all of them).
    @State var hueRange = HueSaturation.Range.master
    /// A section just added from the + (by its title): the Inspector scrolls to it, so it's never added out of view.
    @State var reveal: String?
    @State var rampOrigin: [Clip]?
    /// Where the playhead was before a ramp dot's drag moved it to the dot; put back when the drag ends.
    @State var rampPlayhead: Double?
    /// While a zoom dot is dragged: where the playhead was, to go back to after.
    @State var zoomPlayhead: Double?

    var selected: [Clip] {
        model.project.clips.filter { model.selection.contains($0.id) }
    }

    var body: some View {
        let clips = selected
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Group {
                    if !clips.isEmpty, clips.allSatisfy({ $0.kind == .solid }) {
                        SolidIcon().frame(width: 15, height: 11)
                    } else {
                        Image(systemName: headerSymbol(clips)).font(.system(size: 12, weight: .medium))
                    }
                }
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 18)
                Text(title(clips))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()
                // Add effect: one video, photo or solid picked.
                // + and ⋯ together, close like a small toolbar.
                HStack(spacing: 2) {
                    let visual = clips.filter { $0.kind != .audio }, sound = clips.filter { $0.kind == .audio }
                    let pictures = !visual.isEmpty && visual.allSatisfy(\.isTransformable)
                    if pictures || !sound.isEmpty { addEffectButton(pictures ? visual : [], sound: sound) }
                    // The whole clip: copy and paste all its properties, reset them, take its effects off.
                    if !clips.isEmpty { ClipPropertiesMenu(model: model) }
                }
            }
            // 3 points less on the right: the header's ⋯ (in a 24-point button) lines up with the sections' (in 18).
            .padding(.leading, 16)
            .padding(.trailing, 13)
            .frame(height: 44)

            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if clips.isEmpty, showsCaptions {
                        captionSection
                    } else if clips.isEmpty {
                        sequenceSection
                    } else {
                        clipSections(clips)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 18)
            }
            .onChange(of: reveal) { _, title in
                guard let title else { return }
                // Once it's laid out.
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(title, anchor: .top) }
                    reveal = nil
                }
            }
            }
        }
        .background(Theme.panel)
    }

    private func primary(_ clips: [Clip]) -> Clip? {
        clips.first { $0.kind != .audio } ?? clips.first
    }

    /// Captions picked, or the caption track's header clicked.
    private var showsCaptions: Bool {
        model.project.captions != nil && (model.captionsFocused || !model.captionSelection.isEmpty)
    }

    private func title(_ clips: [Clip]) -> String {
        if clips.isEmpty, showsCaptions {
            let n = model.captionSelection.count
            return n > 1 ? "\(n) captions" : n == 1 ? "Caption" : "Captions"
        }
        if clips.isEmpty { return "Sequence" }
        let groups = Set(clips.map { $0.linkID ?? $0.id })
        if groups.count == 1, let c = primary(clips) { return model.project.name(of: c) }
        // A video and its own sound are one clip.
        return "\(groups.count) clips"
    }

    private func headerSymbol(_ clips: [Clip]) -> String {
        if clips.isEmpty, showsCaptions { return "captions.bubble" }
        guard let c = primary(clips) else { return "rectangle.on.rectangle" }
        if Set(clips.map { $0.linkID ?? $0.id }).count > 1 { return "square.stack" }
        switch c.kind {
        case .video: return "film"
        case .audio: return "waveform"
        case .image: return "photo"
        case .text: return "textformat"
        case .solid: return "square.fill"
        }
    }
}
