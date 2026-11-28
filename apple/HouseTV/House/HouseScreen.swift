import HouseChannelKit
import SwiftUI
import UIKit

// Port of the Android fork's house/HouseScreen.kt over the HC tvOS room player (HouseRoomController).
private let Panel = Color(argb: 0xE0101418)
private let Muted = Color(argb: 0xFF9AA4AE)
private let Green = Color(argb: 0xFF3FB950)
private let Amber = Color(argb: 0xFFE3B341)
private let Red = Color(argb: 0xFFF85149)
private let DarkGray = Color(argb: 0xFF444444)

/// House: this TV as a House Channel room, plus a small remote for the whole house.
/// OK = pick the house channel · ▼ = sync info (◀ ▶ nudge this room, ▼ again = settings) · ⏯ = pause the house movie ·
/// Back = close the panel, then leave House (the room goes offline; the app's own media plays as usual).
struct HouseScreen: View {
    @EnvironmentObject var state: AppState
    @StateObject private var host = HouseHost()

    var body: some View {
        ZStack {
            Color.black
            HouseRoomView(room: host.room)
            HouseOverlays(host: host, ui: host.ui)
        }
        .onKeys { host.key($0) }
        .onAppear {
            MediaPlayer.shared.stop()           // House plays its own stream; the guide preview mustn't play behind it
            state.menuFocused = false
            let s = state
            host.onLeave = { [weak s] in s?.back() }
            host.appeared()
        }
        .onDisappear { host.room.active = false }
    }
}

/// The room's UIKit player (video + sports ticker), offline when dismantled.
private struct HouseRoomView: UIViewControllerRepresentable {
    let room: HouseRoomController
    func makeUIViewController(context: Context) -> HouseRoomController { room }
    func updateUIViewController(_ vc: HouseRoomController, context: Context) {}
    static func dismantleUIViewController(_ vc: HouseRoomController, coordinator: ()) { vc.active = false }
}

/// The screen's state and key handling (the Compose screen's remembered state + onPreviewKeyEvent).
@MainActor
final class HouseHost: ObservableObject {
    let ui = HouseUi()
    private(set) lazy var room = HouseRoomController(ui: ui)
    var onLeave: () -> Void = {}

    // channel list
    @Published var channels: [RelayChannel]?
    @Published var listError: String?
    @Published var listLoading = false
    @Published var focus = 0
    @Published var firstRow = 0
    static let visibleRows = 11
    /// OK opens the list on key-up; a pick needs a fresh press inside the list.
    private var listArmed = false

    enum ListRow { case channel(RelayChannel), pause(VodInfo), off, leave }

    var rows: [ListRow] {
        guard !listLoading else { return [] }
        var r: [ListRow] = (channels ?? []).map { .channel($0) }
        if let v = ui.vod { r.append(.pause(v)) }
        r += [.off, .leave]
        return r
    }

    func appeared() {
        if room.prefs.roomName == nil { askRoomName() } else { room.active = true }
    }

    func leave() {
        closePanels()
        room.active = false
        onLeave()
    }

    func closePanels() { ui.listOpen = false; room.hideInfo() }

    // MARK: keys

    func key(_ e: KeyEvent) -> Bool {
        // Back closes an open panel first
        if ui.listOpen || ui.infoOpen, e.key == .back {
            if e.isDown { closePanels() }
            return true
        }
        if e.key == .back {
            if e.isDown { leave() }
            return true
        }
        if ui.listOpen { listKey(e); return true }
        if ui.infoOpen && e.isDown { room.bumpInfoTimer() }
        switch e.key {
        case .select, .channelUp, .channelDown:
            // OK opens on key-up, so the same press can't also pick a channel in the list
            if !e.isDown { room.hideInfo(); openList() }
            return true
        case .down:
            if e.isDown && e.repeatCount == 0 {
                if ui.infoOpen { room.hideInfo(); showSettings() } else { room.showInfo() }
            }
            return true
        case .left:
            if ui.infoOpen && e.isDown { room.bumpOffset(-10) }
            return ui.infoOpen
        case .right:
            if ui.infoOpen && e.isDown { room.bumpOffset(10) }
            return ui.infoOpen
        case .playPause:
            if e.isDown { room.togglePause() }
            return true
        default:
            return false
        }
    }

    private func listKey(_ e: KeyEvent) {
        let n = rows.count
        switch e.key {
        case .up: if e.isDown { move(to: max(0, focus - 1), n) }
        case .down: if e.isDown { move(to: min(max(0, n - 1), focus + 1), n) }
        case .channelUp: if e.isDown { move(to: max(0, focus - Self.visibleRows), n) }
        case .channelDown: if e.isDown { move(to: min(max(0, n - 1), focus + Self.visibleRows), n) }
        case .select:
            if e.isDown { if e.repeatCount == 0 { listArmed = true } }
            else if listArmed { listArmed = false; pick(focus) }
        default: break
        }
    }

    /// Moves the cursor and keeps it a row inside the visible window (LiveGuideScreen's firstRow rule).
    private func move(to i: Int, _ n: Int) {
        focus = i
        let shown = Self.visibleRows
        if focus < firstRow + 1 { firstRow = max(0, focus - 1) }
        if focus > firstRow + shown - 2 { firstRow = max(0, min(n - shown, focus - shown + 2)) }
    }

    // MARK: channel list

    private func openList() {
        ui.listOpen = true
        listArmed = false
        channels = nil
        listError = nil
        focus = 0; firstRow = 0
        guard let c = room.relay else { listError = "Not connected to House Channel yet"; return }
        listLoading = true
        Task {
            do {
                let chs = try await c.channels()
                channels = chs
                listLoading = false
                move(to: chs.firstIndex { $0.name == ui.channelName } ?? 0, rows.count)
            } catch {
                listLoading = false
                listError = "\(error)"
            }
        }
    }

    private func pick(_ i: Int) {
        let r = rows
        guard r.indices.contains(i) else { return }
        switch r[i] {
        case .channel(let ch): room.switchHouse(ch.index); ui.listOpen = false
        case .pause: room.togglePause(); ui.listOpen = false
        case .off: room.stopHouse(); ui.listOpen = false
        case .leave: leave()
        }
    }

    func logoURL(_ path: String?) -> String? { path.flatMap { room.relay?.url($0).absoluteString } }
}

// MARK: - drawing

private struct HouseOverlays: View {
    @ObservedObject var host: HouseHost
    @ObservedObject var ui: HouseUi

    var body: some View {
        ZStack {
            if let s = ui.state {
                VStack(spacing: 0) {
                    Text("HOUSE CHANNEL").font(.inter(9, .bold)).tracking(2.sp).foregroundStyle(Muted)
                    Spacer().frame(height: 6.dp)
                    HStack(spacing: 8.dp) {
                        if s.busy { ProgressView().tint(.white).scaleEffect(0.8) }
                        Text(s.title).font(.inter(18, .semibold)).foregroundStyle(.white)
                    }
                    if !s.detail.isEmpty {
                        Text(s.detail).font(.inter(11)).foregroundStyle(Muted).multilineTextAlignment(.center).padding(.top, 4.dp)
                    }
                }
                .padding(.horizontal, 28.dp).padding(.vertical, 18.dp)
                .glassPanel(radius: 14, tint: Color(argb: 0x99101418))
                .frame(maxWidth: 560.dp)
            }
            if let b = ui.banner {
                HStack(spacing: 10.dp) {
                    if let img = ui.bannerLogo { Image(uiImage: img).resizable().scaledToFit().frame(width: 34.dp, height: 22.dp) }
                    Text(b).font(.inter(15, .semibold)).foregroundStyle(.white).lineLimit(1)
                }
                .padding(.horizontal, 18.dp).padding(.vertical, 8.dp)
                .glassPanel(radius: 20, tint: Color(argb: 0x99101418))
                .padding(.top, 24.dp)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            if ui.infoOpen {
                InfoPanel(host: host, ui: ui)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }
            if ui.listOpen {
                ChannelList(host: host, ui: ui)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(width: 960.dp, height: 540.dp)
    }
}

private struct InfoPanel: View {
    @ObservedObject var host: HouseHost
    @ObservedObject var ui: HouseUi

    var body: some View {
        let err = ui.syncErrMs
        let (fg, label): (Color, String) = {
            guard let e = err else { return (Muted, "—") }
            let l = host.room.signed(e) + " ms"
            if abs(e) <= 40 { return (Green, l) }
            if abs(e) <= 250 { return (Amber, l) }
            return (Red, l)
        }()
        VStack(alignment: .leading, spacing: 0) {
            Text(ui.infoTitle).font(.inter(13, .semibold)).foregroundStyle(.white).lineLimit(1).truncationMode(.tail)
            Spacer().frame(height: 8.dp)
            HStack {
                Text("Sync").font(.inter(11)).foregroundStyle(Muted).frame(maxWidth: .infinity, alignment: .leading)
                Text(label).font(.inter(13, .bold)).foregroundStyle(fg)
            }
            HStack {
                Text("Room offset  ◀ ▶").font(.inter(11)).foregroundStyle(Muted).frame(maxWidth: .infinity, alignment: .leading)
                Text(host.room.signed(ui.offsetMs) + " ms").font(.inter(12)).foregroundStyle(.white)
            }
            Spacer().frame(height: 6.dp)
            ForEach(Array(ui.infoRows.enumerated()), id: \.offset) { _, r in
                HStack(alignment: .top, spacing: 0) {
                    Text(r.key).font(.inter(10)).foregroundStyle(Muted).frame(width: 238.dp * 0.42, alignment: .leading)
                    Text(r.value).font(.inter(10)).foregroundStyle(.white).lineLimit(2).truncationMode(.tail)
                        .frame(width: 238.dp * 0.58, alignment: .leading)
                }
                .padding(.vertical, 1.dp)
            }
            Spacer().frame(height: 6.dp)
            Text("▼ settings · Back close").font(.inter(9)).foregroundStyle(Muted)
        }
        .padding(16.dp)
        .frame(width: 270.dp, alignment: .leading)
        .glassPanel(radius: 14, tint: Color(argb: 0x99101418))
        .padding(20.dp)
    }
}

private struct ChannelList: View {
    @ObservedObject var host: HouseHost
    @ObservedObject var ui: HouseUi

    var body: some View {
        let rows = host.rows
        VStack(alignment: .leading, spacing: 0) {
            Text("WATCH ON THE WHOLE HOUSE").font(.inter(9, .bold)).tracking(2.sp).foregroundStyle(Muted)
                .padding(.horizontal, 18.dp)
            Spacer().frame(height: 8.dp)
            if let e = host.listError {
                Text(e).font(.inter(12)).foregroundStyle(Red).lineLimit(3).padding(.horizontal, 18.dp).padding(.bottom, 6.dp)
            }
            if host.listLoading {
                Text("Loading…").font(.inter(12)).foregroundStyle(Muted).padding(.horizontal, 18.dp)
            }
            VStack(alignment: .leading, spacing: 2.dp) {
                ForEach(Array(rows.enumerated()).dropFirst(host.firstRow).prefix(HouseHost.visibleRows), id: \.offset) { i, r in
                    row(r, focused: i == host.focus)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 18.dp)
        .frame(width: 330.dp, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(ZStack { Rectangle().fill(.ultraThinMaterial); Color(argb: 0xB3101418) }
            .overlay(alignment: .trailing) { Rectangle().fill(.white.opacity(0.12)).frame(width: 1) })
    }

    @ViewBuilder private func row(_ r: HouseHost.ListRow, focused: Bool) -> some View {
        switch r {
        case .channel(let ch):
            Row1(title: ch.name, sub: ch.now, number: ch.number, logo: host.logoURL(ch.logoUrl),
                 playing: ch.name == ui.channelName, focused: focused)
        case .pause(let v):
            Row1(title: v.paused ? "Resume the movie" : "Pause the movie", sub: v.title, focused: focused)
        case .off:
            Row1(title: "Turn the house off", sub: "Every room stops", focused: focused)
        case .leave:
            Row1(title: "Leave House", sub: "Back to your own channels and media", focused: focused)
        }
    }
}

private struct Row1: View {
    let title: String
    var sub: String?
    var number: String?
    var logo: String?
    var playing = false
    let focused: Bool

    var body: some View {
        let fg: Color = focused ? .black : .white
        HStack(spacing: 10.dp) {
            ZStack {
                if let logo {
                    RemoteImage(url: logo) { numberText }
                } else { numberText }
            }
            .frame(width: 34.dp, height: 22.dp)
            VStack(alignment: .leading, spacing: 0) {
                Text((playing ? "▶ " : "") + title).font(.inter(13, .semibold)).foregroundStyle(fg).lineLimit(1).truncationMode(.tail)
                if let sub {
                    Text(sub).font(.inter(10)).foregroundStyle(focused ? DarkGray : Muted).lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10.dp).padding(.vertical, 6.dp)
        .frame(height: 40.dp)
        .background(RoundedRectangle(cornerRadius: 10.dp, style: .continuous).fill(focused ? Color.white : .clear))
        .appleFocus(focused, radius: 10, lift: .row, tilts: false)
        .padding(.horizontal, 10.dp)
    }

    @ViewBuilder private var numberText: some View {
        if let number { Text(number).font(.inter(11)).foregroundStyle(focused ? DarkGray : Muted).lineLimit(1).minimumScaleFactor(0.6) }
    }
}
