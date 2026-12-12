import SwiftUI
import IMDKit

/// Full-screen playback (ui/PlayerScreen.kt). Live (`vm` set) adds the info overlay (OK opens, Back closes, 5 s
/// auto-hide) and zapping; films and catch-up get seek controls.
struct PlayerScreen: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @ObservedObject var player = MediaPlayer.shared
    let title: String
    let vm: LiveModel?
    var onPlayEverywhere: (() -> Void)? = nil

    @State private var overlay = false
    @State private var lastKey = Date()
    @State private var leftHeld = false
    @State private var controls = false
    @State private var seekPreview: Int64?

    var body: some View {
        let live = vm != nil
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(fill: app.settings.videoAspect == .FILL).ignoresSafeArea()
            if let vm, overlay { LiveOverlay(vm: vm) }
            if !live && controls { VodControls(title: title, seekTo: seekPreview, onPlayEverywhere: onPlayEverywhere) }
            if !live { VodPlayerButtons() } // Skip intro / Next episode (#71)
            if player.buffering && player.error == nil { Spinner(size: 40.dp) }
            if live && player.shifting && !overlay { ShiftBadge(lastKey: lastKey) } // live pause (#79)
            if showClock { PlayerClockView().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, 27.dp).padding(.trailing, 48.dp) }
            if let err = player.error {
                Text(S.s("live_err_cant_play", vm?.focused?.name ?? title, err)).foregroundStyle(.white).font(.inter(14))
                    .padding(24.dp).background(Color(argb: 0xCC000000))
            }
            if let vm, let ch = vm.lockedChannel {
                // Parental controls kept it from playing (ui/PlayerScreen.kt): OK asks for the PIN again.
                Text(S.s("live_parental_locked", ch.name) + (app.settings.unlockFor == .APP ? "\n" + S.s("live_parental_locked_app") : "")
                     + "\n" + S.s("live_parental_locked_ok"))
                    .font(.inter(14)).foregroundStyle(.white).multilineTextAlignment(.center)
                    .padding(24.dp).glassPanel(radius: 12, tint: Color(argb: 0x8C000000))
            }
            if let vm, !vm.typed.isEmpty { NumberBox(text: vm.typed) }
        }
        .onKeys { e in handle(e) }
        // Leaving full screen: the channel plays on (behind live) in the guide's preview (#79).
        .onDisappear { if live { player.shiftPause(false) } }
        .task(id: lastKey) {
            if overlay || controls {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !Task.isCancelled && !Menus.shared.isOpen { overlay = false; controls = false; seekPreview = nil }
            }
        }
    }

    private var showClock: Bool { app.settings.playerClock == .ALL || (app.settings.playerClock == .LIVE && vm != nil) }

    private func handle(_ e: KeyEvent) -> Bool {
        lastKey = Date()
        if let vm { return liveKey(e, vm) }
        return vodKey(e)
    }

    private func liveKey(_ e: KeyEvent, _ vm: LiveModel) -> Bool {
        if vm.numberKey(e, fullScreen: true) { return true }
        // Live pause (#79): Play/Pause pauses, with or without the overlay.
        if e.key == .playPause && player.shifting {
            if e.isDown && e.repeatCount == 0 { player.shiftPause(!(player.shift?.paused ?? player.paused)) }
            return true
        }
        if overlay {
            if e.key == .back { if e.isDown { overlay = false }; return true }
            return false // the overlay's own handler
        }
        let dpad = parseDpadKeys(app.settings.dpadKeys)
        func arrow(_ k: Dpad, first: Bool) {
            switch dpadAction(k, zapLeftRight: app.settings.zapLeftRight, custom: dpad) {
            case .CHANNEL_PREV: vm.zapBy(-1)
            case .CHANNEL_NEXT: vm.zapBy(1)
            case .WATCHED_BACK: vm.toPreviousChannel(1)
            case .WATCHED_FORWARD: vm.toPreviousChannel(-1)
            case .GUIDE: if first { state.back() }
            case .CATEGORIES: if first { vm.openRail = true; state.back() }
            case .INFO: if first { overlay = true }
            case .SETTINGS: if first { state.push(.settings(group: "PLAYLISTS")) }
            default: break
            }
        }
        switch e.key {
        case .select:
            if !e.isDown && e.repeatCount == 0 { if let ch = vm.lockedChannel { vm.preview(ch) } else { overlay = true } }
            return true
        case .up: if e.isDown { arrow(.UP, first: e.repeatCount == 0) }; return true
        case .down: if e.isDown { arrow(.DOWN, first: e.repeatCount == 0) }; return true
        case .left: if e.isDown { arrow(.LEFT, first: e.repeatCount == 0) }; return true
        case .right: if e.isDown { arrow(.RIGHT, first: e.repeatCount == 0) }; return true
        case .channelUp, .channelDown: if e.isDown { vm.zapBy(e.key == .channelUp ? 1 : -1) }; return true
        case .back: if e.isDown { state.back() }; return true
        default: return false
        }
    }

    private func vodKey(_ e: KeyEvent) -> Bool {
        if seekPreview == nil && VodModel.shared.playerKey(e, controlsShown: controls) { return true } // Skip intro / Next episode (#71)
        switch e.key {
        case .playPause:
            if e.isDown { player.togglePause(); controls = true }
            return true
        case .select:
            if !e.isDown {
                if let s = seekPreview { player.seek(toMs: s); seekPreview = nil; player.setPaused(false) }
                else if controls { player.togglePause() } else { controls = true }
            }
            return true
        case .left, .right:
            if e.isDown {
                controls = true
                let step: Int64 = e.repeatCount > 3 ? 30_000 : 10_000
                let base = seekPreview ?? player.positionMs
                let to = max(0, base + (e.key == .right ? step : -step))
                seekPreview = min(to, player.durationMs ?? to)
            }
            return true
        case .up, .down:
            if e.isDown { controls = true }
            return true
        case .back:
            if e.isDown {
                if seekPreview != nil { seekPreview = nil } else if controls { controls = false } else { player.stop(); state.back() }
            }
            return true
        default: return false
        }
    }
}

/// Films: title, position bar, times, and Play everywhere (House TV).
struct VodControls: View {
    @ObservedObject var player = MediaPlayer.shared
    let title: String
    let seekTo: Int64?
    let onPlayEverywhere: (() -> Void)?
    var body: some View {
        let pos = seekTo ?? player.positionMs
        let dur = player.durationMs ?? 0
        VStack(alignment: .leading, spacing: 10.dp) {
            Spacer()
            Text(title).font(.inter(20, .semibold)).foregroundStyle(.white).lineLimit(1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color(argb: 0x4DFFFFFF))
                Capsule().fill(Color.white).frame(width: dur > 0 ? (864 * Double(pos) / Double(dur)).dp : 0)
            }.frame(height: 4.dp)
            HStack {
                Text(hms(pos)).font(.inter(13)).foregroundStyle(.white)
                if player.paused { Text("❚❚").font(.inter(13)).foregroundStyle(.white) }
                Spacer()
                Text(dur > 0 ? "-" + hms(dur - pos) : "").font(.inter(13)).foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 48.dp).padding(.bottom, 36.dp)
        .background(LinearGradient(colors: [.clear, Color(argb: 0xCC000000)], startPoint: .center, endPoint: .bottom))
    }
    func hms(_ ms: Int64) -> String {
        let s = max(0, ms / 1000); let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

struct PlayerClockView: View {
    var body: some View {
        TimelineView(.everyMinute) { ctx in
            Text(clockTime(Int64(ctx.date.timeIntervalSince1970 * 1000))).font(.inter(14)).foregroundStyle(.white)
                .padding(.horizontal, 14.dp).padding(.vertical, 4.dp)
                .glassPanel(radius: 999, tint: Color(argb: 0x66000000))
        }
    }
}

/// Digits typed on a remote with a number pad.
struct NumberBox: View {
    let text: String
    var body: some View {
        Text(text).font(.inter(28, .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 20.dp).padding(.vertical, 10.dp)
            .glassPanel(radius: 10, tint: Color(argb: 0x8C000000))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, 40.dp).padding(.trailing, 48.dp)
    }
}

/// Info overlay over live full screen (LiveOverlay.kt): now/next, the settings cog and recently watched channels.
struct LiveOverlay: View {
    @ObservedObject var vm: LiveModel
    @ObservedObject var player = MediaPlayer.shared
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @Environment(\.theme) private var theme
    @State private var index = 0
    @State private var hold = ScanHold()

    var body: some View {
        if let ch = vm.channels.first(where: { $0.id == vm.focused?.id }) ?? vm.focused {
            let now = vm.now
            let progs = vm.programmes[ch.id] ?? vm.recentProgrammes[ch.id] ?? []
            let cur = progs.first { $0.start <= now && now < $0.stop }
            let next = progs.first { $0.start >= (cur?.stop ?? now) }
            let progress = cur.map { min(max(Double(now - $0.start) / Double($0.stop - $0.start), 0), 1) }
            let recents = vm.recents
            let k = player.shifting ? ShiftButtons.count : 0 // live pause buttons after the cog (#79)
            let house = app.houseOn ? 1 : 0 // one-press "Watch on the whole house" (after shift buttons)
            let titleScale = app.settings.titleSize.scale
            ZStack(alignment: .topLeading) {
                LinearGradient(stops: [.init(color: Color(argb: 0x99000000), location: 0), .init(color: .clear, location: 0.18)], startPoint: .top, endPoint: .bottom)
                LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: Color(argb: 0xD9000000), location: 0.75), .init(color: Color(argb: 0xF2000000), location: 1)], startPoint: .top, endPoint: .bottom)
                Text(vm.entry?.title ?? "").font(.inter(16, .semibold)).foregroundStyle(.white).lineLimit(1)
                    .padding(.leading, 48.dp).padding(.top, 28.dp)
                Text(clockTime(now)).font(.inter(20, .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 48.dp).padding(.top, 26.dp)
                VStack(alignment: .leading, spacing: 0) {
                    Spacer()
                    HStack(alignment: .top, spacing: 18.dp) {
                        // Channel logo size (#80), no grey box.
                        let k = logoScale(app.settings.logoSize.scale, room: .greatestFiniteMagnitude)
                        ChannelLogo(url: ch.logo, name: ch.name, fontSize: 18).padding(6.dp)
                            .frame(width: (84 * k).dp, height: (60 * k).dp)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(cur?.title ?? S.s("live_no_guide_info")).font(.inter(24 * titleScale, .semibold)).foregroundStyle(.white).lineLimit(1)
                            HStack(spacing: 10.dp) {
                                if let cur, let progress, !cur.fromName { // name as guide: its day-long times mean nothing
                                    Text("\(clockTime(cur.start)) – \(clockTime(cur.stop))").font(.inter(13)).foregroundStyle(.white)
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 2.dp).fill(Color(argb: 0x33FFFFFF))
                                        RoundedRectangle(cornerRadius: 2.dp).fill(Color.white).frame(width: (120 * progress).dp)
                                    }.frame(width: 120.dp, height: 3.dp)
                                    Text(S.s("live_overlay_min_left", Int((cur.stop - now + 59_999) / 60_000))).font(.inter(13)).foregroundStyle(theme.colors.muted.color)
                                }
                            }.padding(.top, 4.dp)
                            // The playlist on its own bold line, under the times (#105, upstream d8d87b5).
                            if app.settings.playlistInPlayer, let pl = app.providers.first(where: { $0.id == ch.provider })?.name {
                                Text(pl).font(.inter(13, .bold)).foregroundStyle(.white).lineLimit(1).padding(.top, 6.dp)
                            }
                            HStack(spacing: 8.dp) {
                                let num = app.settings.showChannelNumbers ? ch.number.map { "\($0)  " } ?? "" : ""
                                // Name as guide: the title above is already the channel's name.
                                if cur?.fromName != true { Text(num + ch.name).font(.inter(14 * titleScale, .medium)).foregroundStyle(.white).lineLimit(1) }
                                if ch.hasCatchUp { CatchUpClock() }
                                ForEach(badges(player.formats), id: \.self) { Badge(text: $0) }
                            }.padding(.top, 6.dp)
                            if let d = cur?.desc {
                                Text(d).font(.inter(13)).lineSpacing(5.dp).foregroundStyle(Color(argb: 0xFFDDE3F0)).lineLimit(3)
                                    .frame(width: 600.dp, alignment: .leading).padding(.top, 6.dp)
                            }
                            if let next, !next.fromName {
                                Text(S.s("live_overlay_next", clockTime(next.start), next.title)).font(.inter(13)).foregroundStyle(theme.colors.muted.color)
                                    .lineLimit(1).padding(.top, 6.dp)
                            }
                        }
                    }
                    .padding(.horizontal, 48.dp)
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color(argb: 0x33FFFFFF))
                        if let progress { Rectangle().fill(Color.white).frame(width: (960 * progress).dp) }
                    }.frame(height: 2.dp).padding(.top, 14.dp)
                    HStack(spacing: 10.dp) {
                        card(focused: index == 0, width: 56) {
                            Image("ic_tab_settings").renderingMode(.template).resizable().scaledToFit().frame(width: 26.dp, height: 26.dp)
                                .foregroundStyle(index == 0 ? theme.colors.onFocus.color : .white)
                        }
                        if k > 0 { ShiftButtons(focus: (1...k).contains(index) ? index - 1 : nil) }
                        if house > 0 {
                            let f = index == 1 + k
                            card(focused: f, width: 220) {
                                HStack(spacing: 8.dp) {
                                    Image(systemName: "house.fill").resizable().scaledToFit().frame(width: 20.dp, height: 20.dp)
                                        .foregroundStyle(f ? theme.colors.onFocus.color : .white)
                                    Text(S.s("live_menu_watch_on_house"))
                                        .font(.inter(13 * titleScale, .semibold))
                                        .foregroundStyle(f ? theme.colors.onFocus.color : .white)
                                        .lineLimit(2)
                                }.padding(.horizontal, 10.dp)
                            }
                        }
                        if !recents.isEmpty { Rectangle().fill(Color(argb: 0x4DFFFFFF)).frame(width: 1.dp).padding(.horizontal, 4.dp).padding(.vertical, 12.dp) }
                        ForEach(Array(recents.prefix(8).enumerated()), id: \.element.id) { i, r in
                            let f = index == i + 1 + k + house
                            let rp = (vm.recentProgrammes[r.id] ?? []).first { $0.start <= now && now < $0.stop }
                            card(focused: f, width: 190) {
                                let fg: Color = f ? theme.colors.onFocus.color : .white
                                HStack(spacing: 8.dp) {
                                    ChannelLogo(url: r.logo, name: r.name, fontSize: 12).padding(3.dp)
                                        .frame(width: 48.dp, height: 34.dp)
                                    VStack(alignment: .leading, spacing: 0) {
                                        // Name as guide: the name has the room the title had.
                                        Text((app.settings.showChannelNumbers ? r.number.map { "\($0)  " } ?? "" : "") + r.name)
                                            .font(.inter(12 * titleScale, .semibold)).foregroundStyle(fg).lineLimit(rp?.fromName == true ? 2 : 1)
                                        if rp?.fromName != true {
                                            Text(rp?.title ?? S.s("live_no_guide_info")).font(.inter(11 * titleScale)).foregroundStyle(fg.opacity(0.75)).lineLimit(2)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }.padding(8.dp)
                            }
                        }
                    }
                    .frame(height: 78.dp)
                    .padding(.horizontal, 48.dp).padding(.top, 14.dp).padding(.bottom, 24.dp)
                }
            }
            .onAppear { if k > 0 { index = 2 } } // OK, OK pauses (#79)
            .onKeys { e in
                let n = min(recents.count, 8) + k + house
                if e.key == .select, index >= 1, index <= k { ShiftButtons.press(index - 1, e, hold: hold); return true }
                switch e.key {
                case .left: if e.isDown { index = max(0, index - 1) }
                case .right: if e.isDown { index = min(n, index + 1) }
                case .select:
                    if !e.isDown && e.repeatCount == 0 {
                        if index == 0 { playerMenu(ch) }
                        else if house > 0 && index == 1 + k { app.watchOnHouse(ch, vm: vm, state: state) }
                        else if recents.indices.contains(index - 1 - k - house) { vm.switchTo(recents[index - 1 - k - house]) }
                    }
                case .up, .down: break
                default: return false
                }
                return true
            }
        }
    }

    private func card<C: View>(focused: Bool, width: Double, @ViewBuilder content: () -> C) -> some View {
        content().frame(width: width.dp, height: 78.dp)
            .background(RoundedRectangle(cornerRadius: 6.dp, style: .continuous).fill(focused ? theme.colors.focus.color : Color(argb: 0x33FFFFFF)))
            .appleFocus(focused, radius: 6, lift: .tile)
    }

    private func playerMenu(_ ch: LiveChannel) {
        let aspect = app.settings.videoAspect
        let fav = app.userIsFavourite(ch.id)
        func show() {
            Menus.shared.show(MenuSpec(title: ch.name, items: [
                .init(label: S.s("live_menu_aspect", aspectLabel(app.settings.videoAspect))) {
                    let all = VideoAspect.allCases
                    app.updateSettings { $0.videoAspect = all[(all.firstIndex(of: $0.videoAspect)! + 1) % all.count] }
                    show()
                },
                .init(label: fav ? S.s("live_menu_fav_remove") : S.s("live_menu_fav_add")) { vm.toggleFavourite(ch); Menus.shared.close() },
            ]))
        }
        _ = aspect
        show()
    }

    private func aspectLabel(_ a: VideoAspect) -> String {
        switch a { case .AUTO: S.s("set_a_aspect_auto"); case .WIDE: "16:9"; case .STANDARD: "4:3"; case .FILL: S.s("set_a_aspect_fill") }
    }
}
