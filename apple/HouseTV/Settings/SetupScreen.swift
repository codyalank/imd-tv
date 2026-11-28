import SwiftUI
import IMDKit

/// Add a playlist (ui/ProviderFormScreen.kt): labels beside the fields, progress on the right.
struct SetupScreen: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveModel
    @Environment(\.theme) private var theme

    @State private var type: Provider.SourceType = .xtream
    @State private var url = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var epg = ""
    @State private var agent = ""
    @State private var name = ""
    @State private var focus = 0
    @State private var busy = false
    @State private var error: String?
    @State private var result: String?
    @State private var shown = false

    enum Row: Equatable { case types, url, user, pass, epg, agent, name, save, next }

    private var rows: [Row] {
        var r: [Row] = [.types, .url]
        if type == .xtream { r += [.user, .pass] } else { r += [.epg] }
        r += [.agent, .name]
        if result == nil { r.append(.save) }
        r.append(.next)
        return r
    }

    var body: some View {
        let r = rows
        let f = r[min(focus, r.count - 1)]
        ZStack(alignment: .topLeading) {
            theme.colors.vodBg.color.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 8.dp) {
                Text(S.s("set_b_add_playlist")).font(.inter(24)).foregroundStyle(.white)
                HStack(alignment: .top, spacing: 32.dp) {
                    VStack(alignment: .leading, spacing: 8.dp) {
                        HStack(spacing: 12.dp) {
                            ForEach([Provider.SourceType.xtream, .m3u], id: \.self) { t in
                                button((t == type ? "● " : "○ ") + t.rawValue.uppercased(), focused: f == .types && t == type, wide: false)
                            }
                        }
                        field(type == .xtream ? S.s("set_b_server_url") : S.s("set_b_playlist_url"), url, f == .url)
                        if type == .xtream {
                            field(S.s("set_b_username"), user, f == .user)
                            field(S.s("set_b_password"), shown ? pass : String(repeating: "•", count: pass.count), f == .pass)
                        } else {
                            field(S.s("set_b_epg_urls"), epg, f == .epg)
                        }
                        field(S.s("set_b_user_agent"), agent, f == .agent)
                        field(S.s("set_b_name_optional"), name.isEmpty ? S.s("set_b_automatic") : name, f == .name)
                        if result == nil {
                            button(S.s("set_b_save"), focused: f == .save, wide: true)
                            if let error, !busy { Text(error).font(.inter(13)).foregroundStyle(Color(argb: 0xFFFF8A80)).lineLimit(3) }
                        }
                        button(S.s("set_b_watch"), focused: f == .next, wide: true, enabled: result != nil).padding(.top, 4.dp)
                    }
                    .frame(width: 560.dp)
                    .opacity(busy ? 0.45 : 1)
                    VStack(spacing: 12.dp) {
                        if busy {
                            Spinner(size: 32.dp)
                            Text(S.s("set_b_loading_playlist")).font(.inter(14)).foregroundStyle(.white)
                        }
                        if let result { Text(result).font(.inter(14)).foregroundStyle(.white) }
                    }
                    .frame(width: 240.dp).padding(.top, 56.dp)
                }
            }
            .padding(.horizontal, 48.dp).padding(.vertical, 28.dp)
        }
        .onKeys { e in key(e, r) }
    }

    private func field(_ label: String, _ value: String, _ focused: Bool) -> some View {
        HStack(spacing: 0) {
            Text(label).font(.inter(14)).foregroundStyle(Color(white: 0.8)).frame(width: 170.dp, alignment: .leading)
            Text(value.isEmpty ? " " : value).font(.inter(20)).foregroundStyle(.white).lineLimit(1)
                .padding(12.dp).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 8.dp).stroke(focused ? Color.white : Color.gray, lineWidth: 2.dp))
        }
    }

    private func button(_ text: String, focused: Bool, wide: Bool, enabled: Bool = true) -> some View {
        Text(text).font(.inter(wide ? 18 : 15)).foregroundStyle(focused ? Color.black : enabled ? .white : .gray)
            .padding(.vertical, 6.dp).padding(.horizontal, 16.dp)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(Capsule().fill(focused ? Color.white : Color(argb: 0x33FFFFFF)))
    }

    private func key(_ e: KeyEvent, _ r: [Row]) -> Bool {
        guard e.isDown || e.key == .select else { return e.key != .back }
        let f = r[min(focus, r.count - 1)]
        switch e.key {
        case .up: focus = max(0, focus - 1)
        case .down: focus = min(r.count - 1, focus + 1)
        case .left, .right:
            if f == .types { type = type == .xtream ? .m3u : .xtream }
            if f == .pass { shown.toggle() }
        case .select:
            guard !e.isDown, !busy else { return true }
            switch f {
            case .types: type = type == .xtream ? .m3u : .xtream
            case .url: edit(S.s(type == .xtream ? "set_b_server_url" : "set_b_playlist_url"), url, keyboard: .URL) { url = $0 }
            case .user: edit(S.s("set_b_username"), user) { user = $0 }
            case .pass: edit(S.s("set_b_password"), pass, secure: true) { pass = $0 }
            case .epg: edit(S.s("set_b_epg_urls"), epg, keyboard: .URL) { epg = $0 }
            case .agent: edit(S.s("set_b_user_agent"), agent) { agent = $0 }
            case .name: edit(S.s("set_b_name_optional"), name) { name = $0 }
            case .save: save()
            case .next:
                if result != nil {
                    state.stack = [.live]; state.tab = .LIVE
                    live.reload()
                }
            }
        case .back:
            if app.providers.isEmpty { return false } // first run: Back leaves the app
            state.back()
        default: return false
        }
        return true
    }

    private func edit(_ title: String, _ v: String, secure: Bool = false, keyboard: UIKeyboardType = .default, _ set: @escaping (String) -> Void) {
        Task { if let t = await Remote.shared.editText(v, title: title, secure: secure, keyboard: keyboard) { set(t.trimmingCharacters(in: .whitespacesAndNewlines)) } }
    }

    private func save() {
        error = nil
        let n = name.isEmpty ? (type == .xtream ? (URL(string: url)?.host ?? "Playlist") : "Playlist") : name
        let p = Provider(name: n, type: type, server: type == .xtream ? url : "", format: .ts,
                         userAgent: agent.isEmpty ? nil : agent,
                         epgUrls: epg.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "," }).map(String.init))
        let s = type == .xtream ? ProviderSecret(login: Login(username: user, password: pass)) : ProviderSecret(url: url)
        busy = true
        Task {
            await app.add(p, s)
            busy = false
            if let info = try? app.store?.lastSync(provider: p.id), info.channels > 0 {
                result = S.s("set_b_loaded_channels", info.channels)
                focus = rows.firstIndex(of: .next) ?? 0
            } else {
                error = app.lastError ?? "Nothing loaded"
                app.remove(p)
            }
        }
    }
}
