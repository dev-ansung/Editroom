import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// ⋯ beside the +: the picked clips' properties as a whole.
struct ClipPropertiesMenu: View {
    @ObservedObject var model: EditorModel
    @State private var hovering = false

    var body: some View {
        Menu {
            // (Their shortcuts are the Clip menu's; given here too, they'd run twice.)
            Button("Copy Properties") { model.copyProperties() }.disabled(!model.canCopyProperties)
            Button("Paste Properties") { model.pasteProperties() }.disabled(!model.canPasteProperties)
            Divider()
            Button("Reset All") { model.resetProperties() }.disabled(!model.canResetProperties)
            Button("Remove All Effects") { model.removeEffects() }.disabled(!model.canRemoveEffects)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11.5, weight: .bold))
                .rotationEffect(.degrees(90))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(hovering ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Clip properties")
    }
}

/// Add effect: a quiet + at the top right of the Inspector, with what isn't on the clip yet.
struct AddEffectButton: View {
    var grade: (() -> Void)? = nil
    var hueSaturation: (() -> Void)? = nil
    var levels: (() -> Void)? = nil
    let mask: (() -> Void)?
    let greenScreen: (() -> Void)?
    var backgroundFill: (() -> Void)? = nil
    var blur: (() -> Void)? = nil
    /// For sound: grading, masking and sound each in a group of their own.
    var voiceIsolation: (() -> Void)? = nil
    /// Effects copied from another clip, to paste onto this one.
    var pastes: [(String, () -> Void)] = []
    @State private var hovering = false

    var body: some View {
        let picture = mask != nil || greenScreen != nil || backgroundFill != nil || blur != nil
        if grade != nil || hueSaturation != nil || levels != nil || picture || voiceIsolation != nil || !pastes.isEmpty {
            Menu {
                if let grade { Button("Color", action: grade) }
                if let hueSaturation { Button("Hue/Saturation", action: hueSaturation) }
                if let levels { Button("Levels", action: levels) }
                // Colour above, the rest below.
                if (grade != nil || hueSaturation != nil || levels != nil) && picture { Divider() }
                if let mask { Button("Mask", action: mask) }
                if let greenScreen { Button("Green Screen", action: greenScreen) }
                if let backgroundFill { Button("Background Fill", action: backgroundFill) }
                if let blur { Button("Blur", action: blur) }
                if let voiceIsolation {
                    if grade != nil || hueSaturation != nil || levels != nil || picture { Divider() }
                    Button("Voice Isolation", action: voiceIsolation)
                }
                if !pastes.isEmpty {
                    Divider()
                    ForEach(pastes.indices, id: \.self) { i in Button(pastes[i].0, action: pastes[i].1) }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(hovering ? 0.1 : 0)))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .help("Add effect")
        }
    }
}

/// While a file's sound is being split for Voice Isolation: a small spinner and how far along, beside the section's title.
struct EnhanceStatus: View {
    @ObservedObject var media: MediaStore
    let files: Set<UUID>

    var body: some View {
        let working = files.compactMap { media.enhanceProgress[$0] }
        if !working.isEmpty {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 10, height: 10)
                Text("\(Int((working.reduce(0, +) / Double(working.count) * 100).rounded()))%")
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
            }
            .padding(.leading, 4)
            .transition(.opacity)
        }
    }
}

/// A title's words, outlined while typing in it like the other fields.
struct TitleTextBox: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 11.5))
            .scrollContentBackground(.hidden)
            .focused($focused)
            .padding(6)
            .frame(height: 68)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.text.opacity(focused ? 0.85 : 0)))
    }
}

/// A choice of a few, side by side in one field, the picked one raised (Regular or Bold).
struct Segments: View {
    let options: [String]
    let selected: Int
    let pick: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                Segment(title: options[i], on: i == selected) { if i != selected { pick(i) } }
            }
        }
        .padding(2)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.ink.opacity(0.05)))
    }

    private struct Segment: View {
        let title: String
        let on: Bool
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                Text(title)
                    .font(.system(size: 11, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Theme.text : (hovering ? Theme.text : Theme.textDim))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Theme.ink.opacity(0.14) : (hovering ? Theme.hover : .clear)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}
