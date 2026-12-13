import SwiftUI
import IMDKit

/// Follower-only first run (feat/tvos): a box with zero playlists signs into the house with just a relay URL and a
/// room name. No Add-playlist gate — a follower never resolves provider streams on its own; it mirrors what the relay
/// says is playing. After Save the app opens straight into the House tab.
///
/// The user can still add a playlist later (Settings › Playlists); that turns the full UI back on unless
/// `follower_only` is explicitly set (Settings › House, or `-follower_only YES` launch arg).
struct FollowerSetupScreen: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @Environment(\.theme) private var theme

    @State private var relay: String = HousePrefs().serverOverride ?? HousePrefs.defaultServer
    @State private var room: String = HousePrefs().roomName ?? ""
    @State private var focus: Row = .relay
    @State private var error: String?

    enum Row: CaseIterable { case relay, room, save }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ThemeBackground()
            form
            SetupLogo()
        }
        .onKeys { e in key(e) }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 8.dp) {
            SetupHeading(title: "Follower",
                         text: "This box mirrors the House Channel. Enter the relay URL and give this room a name. You can add a playlist later.")
            VStack(alignment: .leading, spacing: 8.dp) {
                field("Relay URL", relay, focus == .relay)
                field("Room name", room, focus == .room)
                button(S.s("set_b_save"), focused: focus == .save)
                if let error { Text(error).font(.inter(13)).foregroundStyle(Color(argb: 0xFFFF8A80)).lineLimit(3) }
            }
            .frame(width: 560.dp)
        }
        .padding(.horizontal, 48.dp).padding(.vertical, 28.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func field(_ label: String, _ value: String, _ focused: Bool) -> some View {
        HStack(spacing: 0) {
            Text(label).font(.inter(14)).foregroundStyle(theme.colors.muted.color).frame(width: 170.dp, alignment: .leading).lineLimit(2)
            Text(value.isEmpty ? " " : value).font(.inter(20)).foregroundStyle(.white).lineLimit(1)
                .padding(12.dp).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12.dp).fill(Color(argb: 0x14FFFFFF)))
                .overlay(RoundedRectangle(cornerRadius: 12.dp).stroke(focused ? Color.white : .clear, lineWidth: 2.dp))
        }
    }

    private func button(_ text: String, focused: Bool) -> some View {
        Text(text).font(.inter(16)).foregroundStyle(focused ? Color.black : .white)
            .padding(.vertical, 11.dp).frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16.dp).fill(focused ? Color.white : Color(argb: 0x29FFFFFF)))
            .appleFocus(focused, radius: 16, lift: .tile)
    }

    private func key(_ e: KeyEvent) -> Bool {
        guard e.isDown || e.key == .select else { return e.key != .back }
        let rows = Row.allCases
        switch e.key {
        case .up: if let i = rows.firstIndex(of: focus), i > 0 { focus = rows[i - 1] }
        case .down: if let i = rows.firstIndex(of: focus), i + 1 < rows.count { focus = rows[i + 1] }
        case .select:
            guard !e.isDown else { return true }
            switch focus {
            case .relay: edit("Relay URL", relay, keyboard: .URL) { relay = $0 }
            case .room: edit("Room name", room) { room = $0 }
            case .save: save()
            }
        case .back:
            // A follower-only first run has nowhere else to go: Back leaves the app (matches SetupScreen's root).
            if app.providers.isEmpty { return false }
            state.back()
        default: return false
        }
        return true
    }

    private func edit(_ title: String, _ v: String, keyboard: UIKeyboardType = .default, _ set: @escaping (String) -> Void) {
        Task {
            if let t = await Remote.shared.editText(v, title: title, secure: false, keyboard: keyboard) {
                set(t.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private func save() {
        let url = relay.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !url.isEmpty, let u = URL(string: url), u.scheme == "http" || u.scheme == "https", u.host?.isEmpty == false else {
            error = "Enter a full URL, with http:// or https://"; return
        }
        let name = room.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            error = "Give this room a name"; return
        }
        let prefs = HousePrefs()
        prefs.serverOverride = url
        prefs.roomName = String(name.prefix(40))
        // Not setting `followerOnly = true` here: the pref is reserved for the explicit launch-arg override. A
        // box with zero playlists is follower-only by necessity (AppModel.isFollowerOnly treats empty providers as
        // follower-only), and adding a playlist later naturally turns the full UI back on.
        error = nil
        // House wins over any last-channel-on-start: a follower has no local playlist to start on.
        state.stack = [.live]
        state.selectTab(.HOUSE)
    }
}
