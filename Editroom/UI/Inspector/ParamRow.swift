import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// One parameter: icon, name, slider, typed value, and an optional trailing control.
struct ParamRow: View {
    let icon: RowIcon
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    var logarithmic = false
    /// What ↑/↓ change it by (ten times with Shift); nil goes by what the field shows.
    var step: Double?
    let format: (Double) -> String
    let onEditing: (Bool) -> Void
    let onChange: (Double) -> Void
    var trailing: AnyView?
    /// A small button inside the value field, on its right (the speed ramp).
    var inside: AnyView?
    /// Wider for a section whose names are longer (Saturation, Lightness), so they don't wrap.
    var labelWidth: CGFloat = 52
    /// The value's type size.
    var valueSize: CGFloat = 11.5

    @State private var text = ""
    @State private var cancelled = false
    @FocusState private var focused: Bool

    private var normalised: Double {
        let v = min(max(value, range.lowerBound), range.upperBound)
        if logarithmic { return (log(v) - log(range.lowerBound)) / (log(range.upperBound) - log(range.lowerBound)) }
        return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private func denormalise(_ n: Double) -> Double {
        if logarithmic { return exp(log(range.lowerBound) + n * (log(range.upperBound) - log(range.lowerBound))) }
        return range.lowerBound + n * (range.upperBound - range.lowerBound)
    }

    var body: some View {
        HStack(spacing: 8) {
            RowIconView(icon: icon)
                .foregroundStyle(Theme.textDim)
                .frame(width: 18)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text)
                .frame(width: labelWidth, alignment: .leading)
            ThinSlider(value: normalised, onEditing: onEditing) { onChange(denormalise($0)) }
            // Always a text field, so Tab moves to the next row's value like any form. Return or leaving the
            // field applies what was typed; Esc puts the value back.
            HStack(spacing: 4) {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                    .onSubmit { focused = false }
                    .onExitCommand {
                        cancelled = true
                        focused = false
                    }
                    .onChange(of: focused) { _, isFocused in
                        if isFocused {
                            cancelled = false
                        } else {
                            if !cancelled { commit() }
                            text = format(value)
                        }
                    }
                    .onChange(of: value) { _, v in
                        if !focused { text = format(v) }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .inspectorDiscardFocus)) { _ in
                        if focused {
                            cancelled = true
                            focused = false
                            text = format(value)
                        }
                    }
                    .onAppear { text = format(value) }
                    .arrowSteps(focused) { up, big in nudge(up: up, big: big) }
                    .font(Theme.mono(valueSize))
                    .foregroundStyle(Theme.text)
                    .padding(.leading, 6)
                    .padding(.trailing, inside == nil ? 6 : 0)
                    .frame(maxHeight: .infinity)
                    // The whole number part is the click target, not just the digits.
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { focused = true })
                if let inside { inside.padding(.trailing, 4) }
            }
            .frame(width: 68, height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.text.opacity(focused ? 0.85 : 0)))
            if let trailing { trailing }
        }
        .frame(height: 28)
    }

    /// ↑/↓ while typing: the value up or down a step, by what the field shows (1 for whole numbers,
    /// 0.1 for decimals; ten times that with Shift). What's been typed counts as the starting point.
    private func nudge(up: Bool, big: Bool) {
        let shown = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
            .filter { "0123456789.-".contains($0) }
        let start = Double(shown) ?? value
        let step = (self.step ?? (format(value).contains(".") ? 0.1 : 1)) * (big ? 10 : 1)
        // To the next whole step, so 0.47 goes to 0.5, not 0.57.
        let n = (start / step).rounded(up ? .down : .up) + (up ? 1 : -1)
        let v = min(max((n * step * 1e6).rounded() / 1e6, range.lowerBound), range.upperBound)
        onEditing(true)
        onChange(v)
        onEditing(false)
        text = format(v)
        cancelled = false
    }

    /// Reads the number out of whatever is in the field ("100%", "0.50s", "−18.8 dB" all work).
    private func commit() {
        guard text != format(value) else { return }
        let cleaned = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
            .filter { "0123456789.-".contains($0) }
        if let v = Double(cleaned) {
            onEditing(true)
            onChange(min(max(v, range.lowerBound), range.upperBound))
            onEditing(false)
        }
    }
}
