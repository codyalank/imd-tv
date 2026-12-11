import SwiftUI
import IMDKit

/// The form's values, in a class so the phone form (served while the screen is open) always reads the current ones.
@MainActor
final class SetupForm: ObservableObject {
    @Published var type: Provider.SourceType = .xtream
    @Published var url = ""
    @Published var user = ""
    @Published var pass = ""
    @Published var deviceId = ""
    @Published var deviceId2 = ""
    @Published var model = ""
    @Published var epg = ""
    @Published var agent = ""
    @Published var name = ""
}

/// Add a playlist, or edit one (ui/ProviderFormScreen.kt): Xtream, M3U or Stalker portal; labels beside the fields,
/// the phone form's QR code on the right. Plex, Jellyfin, Emby and Stremio are added under Settings › Media servers, as
/// on Android. 1.1.0: in the app's own look, with the welcome page first on the first run and the loading, languages and
/// countries, favourites and summary pages after Save (Settings/SetupPages.swift, Settings/SetupFlow.swift).
struct SetupScreen: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveModel
    @Environment(\.theme) private var theme

    @StateObject private var f = SetupForm()
    @StateObject private var phone = PhoneFormHost()
    @State private var focus = 0
    @State private var shown = false
    @State private var loaded = false
    @State private var page = Page.form

    /// First run's pages (ProviderFormScreen.kt SetupPage); Restore backup has no page here: tvOS has no backup files.
    enum Page { case welcome, form, follower }

    /// The types this form adds.
    static let formTypes: [Provider.SourceType] = [.xtream, .m3u, .stalker]

    enum Row: Equatable { case types, url, user, pass, deviceId, deviceId2, model, epg, agent, name, save }

    private var editId: String? { if case .setup(let id) = state.top { return id }; return nil }
    private var editing: Provider? { editId.flatMap { id in app.providers.first { $0.id == id } } }
    /// The screen the app opened on (a playlist being added there counts: providers isn't empty any more).
    private var firstRun: Bool { editId == nil && state.stack.count == 1 }

    private var rows: [Row] {
        var r: [Row] = editing == nil ? [.types, .url] : [.url]
        switch f.type {
        case .xtream: r += [.user, .pass]
        case .stalker: r += [.user, .pass, .deviceId, .deviceId2, .model]
        default: if editing == nil { r += [.epg] }
        }
        r += [.agent, .name, .save]
        return r
    }

    private var urlLabel: String { S.s(f.type == .xtream ? "set_b_server_url" : f.type == .stalker ? "set_b_portal_url" : "set_b_playlist_url") }
    private var userLabel: String { f.type == .stalker ? S.s("set_b_mac_form") : S.s("set_b_username") }
    private var passLabel: String { f.type == .stalker ? S.s("set_b_serial_optional") : S.s("set_b_password") }

    var body: some View {
        SetupPagesView(flow: app.setup, guide: app.guide, form: { form }, welcome: firstRun && page == .welcome, follower: firstRun && page == .follower,
                       phone: { phoneQr }, onRemote: { page = .form; focus = 0 }, onFollow: { app.setup.error = nil; page = .follower },
                       onFollowBack: { page = .welcome; app.setup.error = nil }, onPaired: { app.setup.follow() },
                       onLeave: leaveImport, onCountries: { app.setup.chooseCountries($0, matchTv: $1) }, onFavourites: { app.setup.pickFavourites($0) },
                       onFinish: finish, onDoneBack: firstRun ? { finish() } : nil)
            .onAppear(perform: load)
            .onDisappear { phone.stop() }
    }

    /// The form takes keys only while it is the page shown.
    private var formActive: Bool {
        let fl = app.setup
        return !(fl.busy || fl.countries != nil || fl.popular != nil || fl.result != nil) && !(firstRun && page != .form)
    }

    private var phoneQr: some View {
        VStack(spacing: 12.dp) {
            if let img = phone.qr {
                Image(uiImage: img).interpolation(.none).resizable().frame(width: 150.dp, height: 150.dp)
                    .padding(10.dp).background(RoundedRectangle(cornerRadius: 8.dp).fill(Color.white))
            }
            Text(phone.qr != nil ? S.s("set_b_phone_scan", phone.address ?? "") : phone.failed ? S.s("set_b_log_no_net") : S.s("set_b_log_preparing"))
                .font(.inter(12)).foregroundStyle(.white).multilineTextAlignment(.center)
        }
    }

    private var form: some View {
        let r = rows
        let cur = r[min(focus, r.count - 1)]
        return VStack(alignment: .leading, spacing: 8.dp) {
            Text(editing.map { S.s("set_b_edit_playlist", $0.name) } ?? S.s("set_b_add_playlist")).font(.inter(24)).foregroundStyle(.white)
                .padding(.trailing, SETUP_LOGO_ROOM)
            HStack(alignment: .top, spacing: 32.dp) {
                VStack(alignment: .leading, spacing: 8.dp) {
                    if editing == nil {
                        HStack(spacing: 12.dp) {
                            ForEach(Self.formTypes, id: \.self) { t in typeChip(t, focused: cur == .types && t == f.type) }
                        }
                    }
                    field(urlLabel, f.url, cur == .url)
                    if f.type == .xtream || f.type == .stalker {
                        field(userLabel, f.user, cur == .user)
                        field(passLabel, shown || f.type == .stalker ? f.pass : String(repeating: "•", count: f.pass.count), cur == .pass,
                              side: f.type == .xtream ? S.s(shown ? "set_b_hide" : "set_b_show") : nil)
                    }
                    if f.type == .stalker {
                        field(S.s("set_b_device_id"), f.deviceId, cur == .deviceId)
                        field(S.s("set_b_device_id2"), f.deviceId2, cur == .deviceId2)
                        field(S.s("set_b_stb_model"), f.model, cur == .model)
                    }
                    if f.type == .m3u, editing == nil { field(S.s("set_b_epg_urls"), f.epg, cur == .epg) }
                    field(S.s("set_b_user_agent"), f.agent, cur == .agent)
                    field(S.s("set_b_name_optional"), f.name.isEmpty ? S.s("set_b_automatic") : f.name, cur == .name)
                    button(S.s("set_b_save"), focused: cur == .save)
                    // Below Save, not above it: a line above pushed Save off the bottom of the Stalker form.
                    if let error = app.setup.error { Text(error).font(.inter(13)).foregroundStyle(Color(argb: 0xFFFF8A80)).lineLimit(3) }
                }
                .frame(width: 560.dp)
                phoneQr.frame(width: 240.dp).padding(.top, 56.dp)
            }
        }
        .padding(.horizontal, 48.dp).padding(.vertical, 28.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onKeys(active: formActive) { e in key(e, rows) } // rows read now: the handler outlives this render
    }

    /// The type picker as Android's: the one picked bold, the focused one white.
    private func typeChip(_ t: Provider.SourceType, focused: Bool) -> some View {
        let on = t == f.type
        return Text(t == .m3u ? "M3U" : t.rawValue.prefix(1).uppercased() + t.rawValue.dropFirst())
            .font(.inter(15, on ? .bold : .regular)).foregroundStyle(focused ? Color.black : on ? .white : theme.colors.muted.color)
            .padding(.horizontal, 20.dp).padding(.vertical, 8.dp)
            .background(RoundedRectangle(cornerRadius: 16.dp).fill(focused ? Color.white : on ? Color(argb: 0x33FFFFFF) : Color(argb: 0x14FFFFFF)))
            .appleFocus(focused, radius: 16, lift: .tile)
    }

    private func field(_ label: String, _ value: String, _ focused: Bool, side: String? = nil) -> some View {
        HStack(spacing: 0) {
            Text(label).font(.inter(14)).foregroundStyle(theme.colors.muted.color).frame(width: 170.dp, alignment: .leading).lineLimit(2)
            Text(value.isEmpty ? " " : value).font(.inter(20)).foregroundStyle(.white).lineLimit(1)
                .padding(12.dp).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12.dp).fill(Color(argb: 0x14FFFFFF)))
                .overlay(RoundedRectangle(cornerRadius: 12.dp).stroke(focused ? Color.white : .clear, lineWidth: 2.dp))
            if let side {
                Text(side).font(.inter(14)).foregroundStyle(.white).frame(width: 90.dp).padding(.vertical, 12.dp)
                    .background(RoundedRectangle(cornerRadius: 12.dp).fill(Color(argb: 0x14FFFFFF))).padding(.leading, 10.dp)
            }
        }
    }

    /// A wide button as the other screens' pills (FormButton).
    private func button(_ text: String, focused: Bool) -> some View {
        Text(text).font(.inter(16)).foregroundStyle(focused ? Color.black : .white)
            .padding(.vertical, 11.dp).frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16.dp).fill(focused ? Color.white : Color(argb: 0x29FFFFFF)))
            .appleFocus(focused, radius: 16, lift: .tile)
    }

    // MARK: start / phone form

    private func load() {
        guard !loaded else { return }
        loaded = true
        app.setup.open(job: editId == nil ? .add : .edit) // an edit still loading in the background keeps its screen
        // Dev provisioning (-provision) is adding a playlist already: straight to the form.
        page = firstRun && !app.provisioned ? .welcome : .form
        if let p = editing {
            let s = app.secret(p)
            f.type = p.type
            f.agent = p.userAgent ?? ""
            f.name = p.name
            switch p.type {
            case .m3u: f.url = s?.url ?? ""
            case .stalker:
                f.url = p.server
                let l = StalkerLogin.from(username: s?.login?.username, password: s?.login?.password)
                f.user = l.mac; f.pass = l.serial ?? ""; f.deviceId = l.deviceId ?? ""; f.deviceId2 = l.deviceId2 ?? ""; f.model = l.model ?? ""
            default: f.url = p.server; f.user = s?.login?.username ?? ""; f.pass = s?.login?.password ?? ""
            }
        }
        startPhone()
    }

    private func startPhone() {
        let edit = editing != nil
        let title = editing.map { S.s("set_b_edit_playlist", $0.name) } ?? S.s("set_b_add_playlist")
        let form = f
        phone.start({
            // Secrets are never sent to the phone (plain HTTP on the LAN): editing, they start blank and blank keeps them.
            let t = form.type.backupName
            let fields = addPlaylistPhoneFields(type: t, url: form.type == .m3u && edit ? "" : form.url, username: form.type == .xtream ? form.user : "",
                                                model: form.model, userAgent: form.agent, name: form.name, epg: form.epg, editing: edit)
            return (edit ? "editplaylist" : "addplaylist", title, edit ? [] : PHONE_FORM_TYPES, t, fields)
        }) { sent in
            guard !app.setup.busy else { return }
            let old = PhonePlaylistForm(["type": form.type.backupName], currentType: form.type.backupName)
            var o = old
            o.url = form.url; o.username = form.user; o.password = form.pass; o.deviceId = form.deviceId; o.deviceId2 = form.deviceId2
            let got = PhonePlaylistForm(sent, currentType: form.type.backupName, editing: edit, old: o)
            if !edit, let t = Provider.SourceType(backupName: got.type), Self.formTypes.contains(t) { form.type = t }
            form.url = got.url; form.agent = got.userAgent; form.name = got.name
            switch form.type {
            case .xtream: form.user = got.username; form.pass = got.password
            case .m3u: form.epg = got.epg
            case .stalker: form.user = got.username; form.pass = got.password; form.deviceId = got.deviceId; form.deviceId2 = got.deviceId2; form.model = got.model
            default: break
            }
            page = .form // from the welcome page too
            focus = rows.firstIndex(of: .save) ?? focus // one OK on Save from here
        }
    }

    // MARK: keys

    private func cycleType(_ d: Int) {
        let i = Self.formTypes.firstIndex(of: f.type) ?? 0
        f.type = Self.formTypes[(i + d + Self.formTypes.count) % Self.formTypes.count]
        app.setup.error = nil
    }

    private func key(_ e: KeyEvent, _ r: [Row]) -> Bool {
        guard e.isDown || e.key == .select else { return e.key != .back }
        let cur = r[min(focus, r.count - 1)]
        switch e.key {
        case .up: focus = max(0, min(focus, r.count - 1) - 1)
        case .down: focus = min(r.count - 1, focus + 1)
        case .left, .right:
            if cur == .types { cycleType(e.key == .left ? -1 : 1) }
            if cur == .pass, f.type == .xtream { shown.toggle() }
        case .select:
            guard !e.isDown else { return true }
            switch cur {
            case .types: cycleType(1)
            case .url: edit(urlLabel, f.url, keyboard: .URL) { f.url = $0 }
            case .user: edit(userLabel, f.user) { f.user = f.type == .stalker ? $0.uppercased() : $0 }
            case .pass: edit(passLabel, f.pass, secure: f.type == .xtream && !shown) { f.pass = $0 }
            case .deviceId: edit(S.s("set_b_device_id"), f.deviceId) { f.deviceId = $0 }
            case .deviceId2: edit(S.s("set_b_device_id2"), f.deviceId2) { f.deviceId2 = $0 }
            case .model: edit(S.s("set_b_stb_model"), f.model) { f.model = $0 }
            case .epg: edit(S.s("set_b_epg_urls"), f.epg, keyboard: .URL) { f.epg = $0 }
            case .agent: edit(S.s("set_b_user_agent"), f.agent) { f.agent = $0 }
            case .name: edit(S.s("set_b_name_optional"), f.name) { f.name = $0 }
            case .save: save()
            }
        case .back:
            if firstRun { page = .welcome; app.setup.error = nil; return true } // the form is left for the welcome page
            if app.providers.isEmpty && state.stack.count <= 1 { return false } // Back leaves the app
            state.back()
        default: return false
        }
        return true
    }

    // MARK: flow

    /// The loading screen's Cancel / Back: an add is undone (back to the form, what was typed still there); an edit goes
    /// on in the background and Settings comes back.
    private func leaveImport() {
        let fl = app.setup
        if fl.job == .edit { state.back(); return }
        if fl.job == .follow { fl.cancelFollow(); page = .follower }
        fl.leave()
        focus = rows.firstIndex(of: .save) ?? 0
    }

    /// The summary's Watch / Finish.
    private func finish() {
        let job = app.setup.job
        app.setup.reset()
        if job != .edit { state.stack = [.live]; state.tab = .LIVE } else { state.back() }
        live.reload()
    }

    private func edit(_ title: String, _ v: String, secure: Bool = false, keyboard: UIKeyboardType = .default, _ set: @escaping (String) -> Void) {
        Task { if let t = await Remote.shared.editText(v, title: title, secure: secure, keyboard: keyboard) { set(t.trimmingCharacters(in: .whitespacesAndNewlines)) } }
    }

    // MARK: save

    private func autoName() -> String {
        if !f.name.isEmpty { return f.name }
        if let h = URL(string: f.url)?.host, f.type != .m3u { return h }
        return f.type == .stalker ? "Portal" : "Playlist"
    }

    private func save() {
        app.setup.error = nil
        let url = f.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, URL(string: url)?.scheme != nil else { app.setup.error = S.s("set_b_enter_full_url"); return }
        let secret: ProviderSecret
        switch f.type {
        case .xtream:
            guard !f.user.isEmpty, !f.pass.isEmpty else { app.setup.error = S.s("set_b_enter_user_pass"); return }
            secret = ProviderSecret(login: Login(username: f.user, password: f.pass))
        case .stalker:
            guard isValidMac(f.user) else { app.setup.error = S.s("set_b_enter_mac_pairs"); return }
            let l = StalkerLogin(mac: f.user.uppercased(), serial: f.pass, deviceId: f.deviceId, deviceId2: f.deviceId2, model: f.model)
            secret = ProviderSecret(login: Login(username: l.mac, password: l.packed() ?? ""))
        default:
            secret = ProviderSecret(url: url)
        }
        var p = editing ?? Provider(name: autoName(), type: f.type, format: .ts)
        p.name = autoName()
        p.server = f.type == .m3u ? "" : url
        p.userAgent = f.agent.isEmpty ? nil : f.agent
        if editing == nil { p.epgUrls = f.epg.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "," }).map(String.init) }
        if let old = editing {
            if !app.setup.edit(old: old, oldSecret: app.secret(old), new: p, secret: secret) { state.back() } // a new name alone
        } else {
            app.setup.add(p, secret)
        }
    }
}

/// Which of the flow's pages shows (ProviderFormScreen.kt's `when`), with the logo top right on all but Welcome.
private struct SetupPagesView<Form: View, Phone: View>: View {
    @ObservedObject var flow: SetupFlow
    @ObservedObject var guide: AppGuide
    @ViewBuilder let form: () -> Form
    let welcome: Bool
    let follower: Bool
    @ViewBuilder let phone: () -> Phone
    let onRemote: () -> Void, onFollow: () -> Void, onFollowBack: () -> Void, onPaired: () -> Void, onLeave: () -> Void
    let onCountries: (Set<String?>?, Bool) -> Void
    let onFavourites: ([String]) -> Void
    let onFinish: () -> Void
    let onDoneBack: (() -> Void)?
    @EnvironmentObject var app: AppModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            ThemeBackground()
            if flow.busy { LoadingView(flow: flow, guide: guide, onLeave: onLeave) }
            else if let c = flow.countries { CountriesView(countries: c, onDone: onCountries).id(flow.providerId) }
            else if let p = flow.popular { FavouritesView(countries: p, onDone: onFavourites).id(flow.providerId) }
            else if flow.result != nil { PlaylistDoneView(flow: flow, guide: guide, onFinish: onFinish, onBack: onDoneBack) }
            else if welcome { WelcomeView(phone: phone(), onRemote: onRemote, onFollow: onFollow) }
            else if follower { FollowerView(sync: app.boxSync, error: flow.error, onPaired: onPaired, onBack: onFollowBack) }
            else { form() }
            if !welcome || flow.busy || flow.result != nil || flow.countries != nil || flow.popular != nil { SetupLogo() }
        }
    }
}
