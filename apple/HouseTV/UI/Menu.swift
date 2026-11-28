import SwiftUI

/// A small D-pad menu in a dialog (ui/ContextMenu.kt); Back dismisses it. Picking an item does not dismiss by itself.
struct MenuSpec: Identifiable {
    struct Item {
        var label: String; var more = false; var enabled = true
        /// Non-nil: a switch in that state (Sort by, View merged channels).
        var toggle: Bool? = nil
        /// A small heading line, not focusable (Change logo's sections).
        var section = false
        var action: () -> Void
    }
    var id = UUID()
    var title: String
    var items: [Item]
    var focus = 0
    var onDismiss: () -> Void = {}
}

@MainActor
final class Menus: ObservableObject {
    static let shared = Menus()
    @Published var stack: [MenuSpec] = []
    /// A long OK opens a menu while the button is still down: OK counts only from the first fresh press after opening.
    private var armed = false

    var isOpen: Bool { !stack.isEmpty }

    func show(_ m: MenuSpec) { stack = [m]; armed = false }
    /// Opens a sub-menu over this one (Back returns to it).
    func push(_ m: MenuSpec) { stack.append(m); armed = false }
    func close() { stack.removeAll() }
    /// Replaces the menu `id` (still open) with `m`, keeping its place: lists that fill in once loaded.
    func replace(_ id: UUID, with m: MenuSpec) {
        guard let i = stack.firstIndex(where: { $0.id == id }) else { return }
        var n = m
        n.focus = min(stack[i].focus, max(0, n.items.count - 1))
        stack[i] = n
    }
    /// The focus on the first item that isn't a heading.
    static func firstFocusable(_ items: [MenuSpec.Item]) -> Int { items.firstIndex { !$0.section } ?? 0 }
    func pop() { if !stack.isEmpty { let m = stack.removeLast(); if stack.isEmpty { m.onDismiss() } } }

    func handle(_ e: KeyEvent) -> Bool {
        guard var m = stack.last else { return false }
        switch e.key {
        case .up:
            if e.isDown { var f = m.focus - 1; while f >= 0, m.items[f].section { f -= 1 }; if f >= 0 { m.focus = f } }
        case .down:
            if e.isDown { var f = m.focus + 1; while f < m.items.count, m.items[f].section { f += 1 }; if f < m.items.count { m.focus = f } }
        case .select:
            if !armed { if e.isDown && e.repeatCount == 0 { armed = true }; return true }
            if !e.isDown, m.items.indices.contains(m.focus), m.items[m.focus].enabled {
                let item = m.items[m.focus]
                stack[stack.count - 1] = m
                item.action()
                return true
            }
        case .back: if !e.isDown { pop() }; return true
        default: break
        }
        if !stack.isEmpty { stack[stack.count - 1] = m }
        return true
    }
}

struct MenuView: View {
    let m: MenuSpec
    @Environment(\.theme) private var theme
    var body: some View {
        // Long lists scroll so the focused item stays in view.
        let maxRows = 12
        let first = max(0, min(m.focus - maxRows / 2, m.items.count - maxRows))
        VStack(alignment: .leading, spacing: 2.dp) {
            Text(m.title).font(.inter(15, .semibold)).foregroundStyle(theme.colors.muted.color).lineLimit(2).padding(.bottom, 10.dp)
            ForEach(Array(m.items.enumerated()).dropFirst(first).prefix(maxRows), id: \.offset) { i, item in
                let f = i == m.focus
                let fg: Color = !item.enabled ? (f ? Color(argb: 0x99000000) : Color(argb: 0x80FFFFFF)) : f ? .black : .white
                if item.section {
                    Text(item.label).font(.inter(13)).foregroundStyle(theme.colors.muted.color)
                        .padding(.top, 8.dp).padding(.bottom, 2.dp).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack {
                        Text(item.label).font(.inter(15)).foregroundStyle(fg).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        if let t = item.toggle { SettingsToggle(on: t, focused: f) }
                        if item.more { Text("›").font(.inter(18)).foregroundStyle(fg).padding(.leading, 12.dp) }
                    }
                    .padding(.horizontal, 14.dp).padding(.vertical, 7.dp)
                    .background(RoundedRectangle(cornerRadius: 8.dp, style: .continuous).fill(f ? Color.white : .clear))
                    .appleFocus(f, radius: 8, lift: .row, tilts: false)
                }
            }
        }
        .frame(width: 420.dp)
        .padding(20.dp)
        .glassPanel(radius: 12, tint: Color(argb: 0xA6101A3A))
    }
}

/// Menus over every screen, with the dialog scrim.
struct MenuLayer: View {
    @ObservedObject var menus = Menus.shared
    var body: some View {
        if let m = menus.stack.last {
            ZStack {
                Color.black.opacity(0.32).ignoresSafeArea()
                MenuView(m: m).transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
            .transition(.opacity)
        }
    }
}
