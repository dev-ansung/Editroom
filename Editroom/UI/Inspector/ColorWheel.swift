import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A tint wheel: drag the puck toward a colour to push that tonal range toward it. Double-click resets.
struct ColorWheel: View {
    let title: String
    let point: WheelPoint
    /// The range's brightness, -100...100, on the hairline under the wheel.
    let level: Double
    let onChange: (WheelPoint) -> Void
    let onLevel: (Double) -> Void
    let onEnd: () -> Void
    @State private var hovering = false
    @State private var dragging = false
    /// The brightness hairline is being dragged: its number stays up, even passing through zero.
    @State private var levelDragging = false

    private static let size: CGFloat = 78

    var body: some View {
        let s = Self.size
        let active = point.x != 0 || point.y != 0
        VStack(spacing: 4) {
            ZStack {
                Circle().fill(Theme.field)
                // Hue ring: red at 0°, green at 120°, blue at 240°, matching the direction the puck tints.
                Circle()
                    .strokeBorder(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, Color(red: 1, green: 0, blue: 1), .red], center: .center), lineWidth: 3)
                    .opacity(hovering || dragging ? 0.95 : 0.6)
                Rectangle().fill(Theme.ink.opacity(0.1)).frame(width: 1, height: s - 14)
                Rectangle().fill(Theme.ink.opacity(0.1)).frame(width: s - 14, height: 1)
                Circle()
                    .fill(active ? Theme.accent : Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.5), lineWidth: 1))
                    .frame(width: dragging ? 13 : 11, height: dragging ? 13 : 11)
                    .offset(x: CGFloat(point.x) * (s / 2 - 8), y: CGFloat(point.y) * (s / 2 - 8))
            }
            .frame(width: s, height: s)
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        dragging = true
                        var x = Double((v.location.x - s / 2) / (s / 2 - 8))
                        var y = Double((v.location.y - s / 2) / (s / 2 - 8))
                        let m = (x * x + y * y).squareRoot()
                        if m > 1 { x /= m; y /= m }
                        // A small dead zone makes it easy to return to exactly neutral.
                        if m < 0.06 { x = 0; y = 0 }
                        onChange(WheelPoint(x: (x * 100).rounded() / 100, y: (y * 100).rounded() / 100))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEnd()
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                onChange(WheelPoint())
                onEnd()
            })
            .help("Drag to tint \(title.lowercased()). Double-click to reset.")
            LevelLine(level: level, dragging: $levelDragging, onChange: onLevel, onEnd: onEnd)
                .padding(.top, 3)
                .help("Drag to brighten or darken the \(title.lowercased()). Double-click to reset.")
            // The level beside the name once it's moved (and while it's being dragged), so a neutral grade stays
            // quiet. Its own fixed width, wide enough for "-100": the name moves once when it appears, and stays
            // put as the digits change.
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(active || level != 0 ? Theme.text : Theme.textDim)
                if level != 0 || levelDragging {
                    Text(level == 0 ? "0" : (level > 0 ? "+" : "") + "\(Int(level))")
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.textDim)
                        .frame(width: 27, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Under a colour wheel: its range's brightness on a hairline, zero marked in the middle. Drag to set,
/// double-click to reset.
private struct LevelLine: View {
    let level: Double
    @Binding var dragging: Bool
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @State private var hovering = false

    private static let width: CGFloat = 66

    var body: some View {
        let w = Self.width
        let x = w / 2 + CGFloat(level / 100) * w / 2
        ZStack(alignment: .leading) {
            Rectangle().fill(Theme.ink.opacity(0.14)).frame(width: w, height: 1)
            Rectangle().fill(Theme.ink.opacity(0.3)).frame(width: 1, height: 6).offset(x: w / 2 - 0.5)
            Capsule().fill(Theme.text.opacity(0.75))
                .frame(width: abs(x - w / 2), height: 2)
                .offset(x: min(x, w / 2))
            Circle()
                .fill(Theme.text)
                .frame(width: 8, height: 8)
                .scaleEffect(dragging || hovering ? 1.2 : 1)
                .offset(x: x - 4)
        }
        .frame(width: w, height: 14)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    dragging = true
                    var value = (Double(v.location.x / w) * 2 - 1) * 100
                    value = min(100, max(-100, value)).rounded()
                    // A small dead zone makes it easy to land exactly on zero.
                    if abs(value) < 3 { value = 0 }
                    onChange(value)
                }
                .onEnded { _ in
                    dragging = false
                    onEnd()
                }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            onChange(0)
            onEnd()
        })
    }
}
