import SwiftUI
import IMDKit

/// Settings (being ported): Playlists for now.
struct SettingsScreen: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveModel
    @Environment(\.theme) private var theme
    @State private var focus = 0

    var body: some View {
        let ps = app.providers
        ZStack(alignment: .topLeading) {
            theme.colors.vodBg.color.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 6.dp) {
                Text(S.s("set_b_settings")).font(.inter(24, .semibold)).foregroundStyle(.white).padding(.bottom, 12.dp)
                Text(S.s("set_a_page_playlists")).font(.inter(14, .semibold)).foregroundStyle(theme.colors.muted.color)
                ForEach(Array(ps.enumerated()), id: \.element.id) { i, p in
                    row(p.name + (p.id == app.current?.id ? "  ✓" : ""), detail(p), focus == i)
                }
                row(S.s("set_b_add_playlist"), "", focus == ps.count)
            }
            .padding(.horizontal, 48.dp).padding(.vertical, 28.dp)
        }
        .onKeys { e in
            let n = ps.count + 1
            switch e.key {
            case .up: if e.isDown { focus = max(0, focus - 1) }
            case .down: if e.isDown { focus = min(n - 1, focus + 1) }
            case .select:
                if e.isLongOk, ps.indices.contains(focus) {
                    let p = ps[focus]
                    Menus.shared.show(MenuSpec(title: p.name, items: [
                        .init(label: S.s("set_b_use_playlist")) { app.select(p); live.reload(); Menus.shared.close() },
                        .init(label: S.s("set_b_update_now")) { Menus.shared.close(); Task { await app.sync(p); live.reload() } },
                        .init(label: S.s("set_b_delete")) { app.remove(p); live.reload(); Menus.shared.close() },
                    ]))
                } else if !e.isDown && e.repeatCount == 0 {
                    if focus == ps.count { state.push(.setup(editId: nil)) }
                    else { app.select(ps[focus]); live.reload() }
                }
            case .back: if e.isDown { state.back() }
            default: return false
            }
            return true
        }
    }

    private func row(_ title: String, _ sub: String, _ f: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2.dp) {
            Text(title).font(.inter(16)).foregroundStyle(f ? Color.black : .white)
            if !sub.isEmpty { Text(sub).font(.inter(12)).foregroundStyle(f ? Color.black.opacity(0.7) : theme.colors.muted.color) }
        }
        .padding(.horizontal, 14.dp).padding(.vertical, 8.dp)
        .frame(width: 560.dp, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8.dp).fill(f ? Color.white : Color(argb: 0x1AFFFFFF)))
    }

    private func detail(_ p: Provider) -> String {
        var s = p.type == .xtream ? "Xtream · \(p.server)" : p.type.rawValue.uppercased()
        if let info = try? app.store?.lastSync(provider: p.id) { s += " · \(info.channels) channels" }
        if app.syncing.contains(p.id) { s += " · updating…" }
        return s
    }
}
