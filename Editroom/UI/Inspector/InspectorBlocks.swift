import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Building blocks

/// A titled group of rows. Click the header to fold it away; the choice is remembered per section.
/// What a section's ⋯ menu offers: copying its values, pasting ones copied from another clip, putting it back to
/// how it starts, or taking an added effect off. Nil items aren't shown.
struct SectionMenu {
    var copy: (() -> Void)?
    var paste: (() -> Void)?
    /// Copy and Paste are offered (greyed while there's nothing to copy or paste).
    var copyable = false
    var reset: (() -> Void)?
    /// Reset is offered (greyed while there's nothing to reset).
    var resettable = false
    var remove: (() -> Void)?
    var isEmpty: Bool { !copyable && !resettable && remove == nil }
}

extension Notification.Name {
    /// Sent before a section Reset/Paste/Remove so any focused inspector text field drops focus
    /// without committing its stale text over the reset or pasted value.
    static let inspectorDiscardFocus = Notification.Name("editroom.inspectorDiscardFocus")
}

extension NSCursor {
    /// Four-way directional arrow cursor styled identically to macOS's `resizeLeftRight` / `resizeUpDown`
    /// (four rounded black triangles with crisp white outlines around an open center, no cross lines).
    static let fourWayArrow: NSCursor = {
        let size: CGFloat = 24
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let cx = rect.midX, cy = rect.midY
            let inner: CGFloat = 4.2    // distance from center to each triangle's base
            let outer: CGFloat = 9.5    // distance from center to each triangle's tip
            let halfBase: CGFloat = 2.6 // half-width of each triangle's base

            let triangles: [NSBezierPath] = [
                // Up
                { let p = NSBezierPath(); p.move(to: NSPoint(x: cx, y: cy + outer)); p.line(to: NSPoint(x: cx + halfBase, y: cy + inner)); p.line(to: NSPoint(x: cx - halfBase, y: cy + inner)); p.close(); return p }(),
                // Right
                { let p = NSBezierPath(); p.move(to: NSPoint(x: cx + outer, y: cy)); p.line(to: NSPoint(x: cx + inner, y: cy - halfBase)); p.line(to: NSPoint(x: cx + inner, y: cy + halfBase)); p.close(); return p }(),
                // Down
                { let p = NSBezierPath(); p.move(to: NSPoint(x: cx, y: cy - outer)); p.line(to: NSPoint(x: cx - halfBase, y: cy - inner)); p.line(to: NSPoint(x: cx + halfBase, y: cy - inner)); p.close(); return p }(),
                // Left
                { let p = NSBezierPath(); p.move(to: NSPoint(x: cx - outer, y: cy)); p.line(to: NSPoint(x: cx - inner, y: cy + halfBase)); p.line(to: NSPoint(x: cx - inner, y: cy - halfBase)); p.close(); return p }(),
            ]

            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
            shadow.shadowOffset = NSSize(width: 0, height: -0.8)
            shadow.shadowBlurRadius = 1.2
            shadow.set()

            NSColor.white.setStroke()
            for p in triangles {
                p.lineWidth = 2.2
                p.lineJoinStyle = .round
                p.stroke()
            }

            NSShadow().set()
            NSColor.black.setFill()
            for p in triangles { p.fill() }
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: size / 2, y: size / 2))
    }()
}

/// Whether each section was left folded, kept by its title.
enum InspectorSectionState {
    static func key(_ title: String) -> String { "inspector.collapsed.\(title)" }
    /// Opened, for a section that's about to appear (an effect just added).
    static func open(_ title: String) { UserDefaults.standard.set(false, forKey: key(title)) }
    @MainActor static func discardFocus() {
        NotificationCenter.default.post(name: .inspectorDiscardFocus, object: nil)
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    let action: (String, () -> Void)?
    let menu: SectionMenu?
    /// Shows a dot beside the title while folded, so a changed section isn't hidden silently.
    let marked: Bool
    /// Beside the title (Grade's before/after eye).
    let accessory: AnyView?
    /// Right after the title, in its colour (Voice Isolation's spinner while it works).
    let status: AnyView?
    @ViewBuilder let content: Content
    // Plain state (saved to defaults by hand) so opening and closing can animate.
    @State private var collapsed: Bool
    private let key: String
    @State private var hovering = false
    /// The pointer is over the section (its header or what's in it): its ⋯ shows.
    @State private var inside = false

    init(_ title: String, action: (String, () -> Void)? = nil, menu: SectionMenu? = nil, collapsedByDefault: Bool = false,
         marked: Bool = false, accessory: AnyView? = nil, status: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.action = action
        self.menu = menu
        self.marked = marked
        self.accessory = accessory
        self.status = status
        self.content = content()
        key = "inspector.collapsed.\(title)"
        _collapsed = State(initialValue: UserDefaults.standard.object(forKey: "inspector.collapsed.\(title)") as? Bool ?? collapsedByDefault)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button { toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 7.5, weight: .bold))
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                            .frame(width: 8)
                        Text(title.uppercased())
                            .font(Theme.label())
                            .kerning(1.6)
                            // Always whole, however much the eye and the rest of the row take.
                            .fixedSize()
                        if let status { status }
                        if marked && collapsed {
                            Circle().fill(Theme.accent).frame(width: 5, height: 5)
                        }
                        if accessory == nil { Spacer(minLength: 0) }
                    }
                    .foregroundStyle(hovering ? Theme.textDim : Theme.textFaint)
                    .frame(height: 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                if let accessory {
                    accessory
                    // The rest of the row still folds and unfolds the section.
                    Color.clear.frame(height: 16).contentShape(Rectangle()).onTapGesture { toggle() }
                }
                if let menu, !menu.isEmpty {
                    if accessory == nil { Spacer(minLength: 0) }
                    SectionMenuButton(title: title, menu: menu)
                        // Only while the pointer's over the section, so the headers stay quiet (its place is kept).
                        .opacity(inside ? 1 : 0)
                        .animation(.easeOut(duration: 0.12), value: inside)
                } else if let action, !collapsed {
                    TextLink(title: action.0, action: action.1)
                }
            }
            if !collapsed {
                // Fades where it is while the section closes over it, like a drawer.
                content.transition(.opacity)
            }
        }
        // Nothing of it shows past its own edges as it opens or closes (a tall section's content never slides over
        // the ones above).
        .clipped()
        // Found by its title, to scroll to when it's just been added.
        .id(title)
        .contentShape(Rectangle())
        .onHover { inside = $0 }
    }

    private func toggle() {
        withAnimation(.easeOut(duration: 0.08)) { collapsed.toggle() }
        UserDefaults.standard.set(collapsed, forKey: key)
    }
}

/// ⋯ at the right of a section's title: Copy, Paste, Reset, Remove Effect.
private struct SectionMenuButton: View {
    let title: String
    let menu: SectionMenu
    @State private var hovering = false

    var body: some View {
        Menu {
            if menu.copyable {
                Button("Copy \(title)") { menu.copy?() }.disabled(menu.copy == nil)
                Button("Paste \(title)") { InspectorSectionState.discardFocus(); menu.paste?() }.disabled(menu.paste == nil)
                if menu.resettable || menu.remove != nil { Divider() }
            }
            if menu.resettable { Button("Reset") { InspectorSectionState.discardFocus(); menu.reset?() }.disabled(menu.reset == nil) }
            if let remove = menu.remove { Button("Remove Effect") { InspectorSectionState.discardFocus(); remove() } }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .bold))
                .rotationEffect(.degrees(90))
                .foregroundStyle(hovering ? Theme.textDim : Theme.textFaint)
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help("\(title) options")
    }
}

private struct TextLink: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.accent : Theme.textDim)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Slim slider: accent fill, white knob.
struct ThinSlider: View {
    /// Normalised 0...1.
    let value: Double
    let onEditing: (Bool) -> Void
    let onChange: (Double) -> Void
    @State private var dragging = false
    @State private var hovering = false

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 13
            let travel = max(1, geo.size.width - knob)
            let x = CGFloat(min(1, max(0, value))) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.12)).frame(height: 2)
                Capsule().fill(Theme.text).frame(width: x + knob / 2, height: 2)
                Circle()
                    .fill(Theme.text)
                    .frame(width: knob, height: knob)
                    .overlay(Circle().strokeBorder(Theme.panel, lineWidth: 3).padding(-3))
                    .scaleEffect(dragging || hovering ? 1.12 : 1)
                    .offset(x: x)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !dragging {
                            dragging = true
                            onEditing(true)
                        }
                        onChange(Double(min(1, max(0, (v.location.x - knob / 2) / travel))))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEditing(false)
                    }
            )
        }
        .frame(height: 20)
    }
}

enum RowIcon {
    case symbol(String)
    case fadeIn
    case fadeOut
}

struct RowIconView: View {
    let icon: RowIcon

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name).font(.system(size: 11, weight: .medium))
        case .fadeIn:
            HStack(spacing: 1) {
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold))
                Capsule().frame(width: 1.5, height: 10)
            }
        case .fadeOut:
            HStack(spacing: 1) {
                Capsule().frame(width: 1.5, height: 10)
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold))
            }
        }
    }
}
