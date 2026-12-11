import Foundation
import IMDKit

/// Where Settings › Media servers › Add … is up to (MediaServerSettings.kt ServerStep).
enum ServerStep {
    case code(String, expl: String, qr: String?)
    case working(String)
    case servers([PlexServer])
    case address
    case signIn(name: String, user: String, password: String, error: String?)
    /// Stremio add-ons entered so far by address (#42), and why the last one wasn't added.
    case addons(names: [String], error: String?)
    case libraries(name: String, libs: [(key: String, title: String, kind: Kind)], skip: Set<String>, provider: Provider, secret: ProviderSecret)
    case adding(String)
    case done(String)
    case failed(String)
}

/// Sign in → libraries → a media-server playlist (Movies + Series only), synced but not made the one in use.
/// One class for Plex (link code), Jellyfin / Emby (address → Quick Connect or password) and Stremio (link code, email +
/// password, or — House TV — an add-on manifest link such as AIOStreams in the email box).
@MainActor
final class ServerAddFlow {
    let type: Provider.SourceType
    private(set) var step: ServerStep? { didSet { onChange() } }
    var onChange: () -> Void = {}
    private var job: Task<Void, Never>?
    private weak var app: AppModel?
    private var base = "", name = ""
    private let device = AppModel.mediaDevice

    init(_ type: Provider.SourceType, app: AppModel) { self.type = type; self.app = app }

    var usesPassword: Bool { type != .plex }
    var addressFirst: Bool { type == .jellyfin || type == .emby }

    private func launch(_ block: @escaping () async throws -> Void) {
        job?.cancel()
        job = Task { [weak self] in
            do { try await block() } catch is CancellationError {} catch {
                guard let self, !Task.isCancelled else { return }
                NSLog("HouseTV: add %@ server failed: %@", self.type.label, "\(error)")
                self.step = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() { job?.cancel(); job = nil; step = nil }

    func start() {
        switch type {
        case .plex: launch { try await self.plexStart() }
        case .jellyfin, .emby: step = .address
        case .stremio: launch { try await self.stremioStart() }
        default: break
        }
    }

    private func sleep2() async throws { try await Task.sleep(nanoseconds: 2_000_000_000) }

    // MARK: Plex

    private func plexStart() async throws {
        let auth = device.plexAuth()
        var token: String?
        while token == nil { // a new code when one expires (15 min)
            let pin = try await auth.createPin()
            step = .code(pin.code, expl: S.s("set_b_plex_code_expl"), qr: PlexAuth.linkPage)
            do {
                while token == nil { try await sleep2(); token = try await auth.pollPin(pin.id) }
            } catch let e as MediaServerError where e.isExpired { token = nil }
        }
        step = .working(S.s("set_b_plex_working"))
        let all = try await auth.servers(accountToken: token!)
        let added = Set((app?.providers ?? []).filter { $0.type == .plex }.compactMap { app?.secret($0)?.login?.username })
        let offer = plexServersToOffer(all, added: added)
        step = all.isEmpty ? .failed(S.s("set_b_plex_no_servers")) : offer.isEmpty ? .failed(S.s("set_b_plex_all_added")) : .servers(offer)
    }

    func pick(_ s: PlexServer) {
        launch {
            self.step = .working(S.s("set_b_plex_working"))
            guard let a = try await MediaServerAccount.plex(s, auth: self.device.plexAuth()) else {
                self.step = .failed(S.s("set_b_plex_unreachable", s.name)); return
            }
            self.libraries(a)
        }
    }

    // MARK: Jellyfin / Emby

    func connect(_ typed: String) {
        let emby = type == .emby
        launch {
            self.step = .working(S.s("set_b_jf_connecting"))
            let typedBase = emby ? embyBase(typed) : jellyfinBase(typed)
            let auth = self.device.jellyfinAuth(emby: emby)
            do { (self.base, self.name) = try await auth.resolve(typedBase) } catch is CancellationError { throw CancellationError() } catch {
                NSLog("HouseTV: no server at %@: %@", typedBase, "\(error)")
                self.step = .failed(S.s("set_b_plex_unreachable", typedBase)); return
            }
            if !(await auth.quickConnectEnabled(self.base)) { self.step = .signIn(name: self.name, user: "", password: "", error: nil); return }
            var creds: JellyfinCredentials?
            while creds == nil { // a new code when one expires
                let qc = try await auth.initiate(self.base)
                self.step = .code(qc.code, expl: S.s("set_b_jf_code_expl"), qr: nil)
                do {
                    while !(try await auth.approved(self.base, secret: qc.secret)) { try await self.sleep2() }
                    creds = try await auth.withQuickConnect(self.base, secret: qc.secret)
                } catch let e as MediaServerError where e.isExpired { creds = nil }
            }
            try await self.jellyfinSignedIn(creds!)
        }
    }

    private func jellyfinSignedIn(_ c: JellyfinCredentials) async throws {
        step = .working(S.s("set_b_jf_connecting"))
        libraries(try await MediaServerAccount.jellyfin(base: base, name: name, credentials: c, auth: device.jellyfinAuth(emby: type == .emby)))
    }

    // MARK: Stremio

    private func stremioStart() async throws {
        let auth = StremioAuth()
        var key: String?
        while key == nil { // a new code every 10 minutes
            let l = try await auth.createLink()
            step = .code(l.code, expl: S.s("set_b_stremio_code_expl"), qr: l.url.isEmpty ? nil : l.url)
            for _ in 0..<300 where key == nil { try await sleep2(); key = await auth.readLink(code: l.code) }
        }
        try await stremioSignedIn(key!, name: "Stremio", server: "https://api.strem.io")
    }

    private func stremioSignedIn(_ key: String, name: String, server: String) async throws {
        step = .working(S.s("set_b_jf_connecting"))
        let auth = StremioAuth()
        let cats = auth.catalogs(isStremioAddonList(key) ? try await auth.addonsAt(key) : try await auth.addons(key))
        if cats.isEmpty { step = .failed(S.s("set_b_stremio_no_catalogs")); return }
        let libs = cats.map { (key: $0.key, title: $0.name, kind: $0.kind) }
        step = .libraries(name: name, libs: libs, skip: Set(libs.filter { plexSkipByDefault($0.title) }.map(\.key)),
                          provider: Provider(name: name, type: .stremio, server: server),
                          secret: ProviderSecret(login: Login(username: "", password: key)))
    }

    // MARK: Stremio add-ons by address, no account (#42, for Nuvio users)

    private var addonList: [(url: String, addon: StremioAddon)] = []

    func startAddons() { job?.cancel(); addonList = []; step = .address }

    func addAddon(_ typed: String) {
        launch {
            let names = self.addonList.map(\.addon.name)
            self.step = .working(S.s("set_b_jf_connecting"))
            // Never the typed address in a message or the log: it can hold keys.
            var got: StremioAddon?
            if let url = stremioAddonManifest(typed) {
                do { got = try await StremioAuth().addon(url) } catch is CancellationError { throw CancellationError() } catch {}
                if let got, !self.addonList.contains(where: { $0.url == url }) { self.addonList.append((url, got)) }
            }
            self.step = .addons(names: self.addonList.isEmpty ? names : self.addonList.map(\.addon.name),
                                error: got == nil ? S.s("set_b_stremio_addon_bad") : nil)
        }
    }

    /// Stream add-ons only: Cinemeta joins them, or there'd be nothing to list.
    func addonsDone() {
        launch {
            self.step = .working(S.s("set_b_jf_connecting"))
            let auth = StremioAuth()
            if self.addonList.allSatisfy({ $0.addon.catalogs.isEmpty }) { self.addonList.append((CINEMETA, try await auth.addon(CINEMETA))) }
            let cats = auth.catalogs(self.addonList.map(\.addon))
            let libs = cats.map { (key: $0.key, title: $0.name, kind: $0.kind) }
            let name = "Stremio add-ons"
            self.step = .libraries(name: name, libs: libs, skip: Set(libs.filter { plexSkipByDefault($0.title) }.map(\.key)),
                                   provider: Provider(name: name, type: .stremio, server: STREMIO_ADDONS_URL),
                                   secret: ProviderSecret(login: Login(username: "", password: stremioAddonsKey(self.addonList.map(\.url)))))
        }
    }

    // MARK: sign in by password (Jellyfin, Emby, Stremio)

    func usePassword() {
        job?.cancel() // stops the code polling
        step = .signIn(name: type == .stremio ? "Stremio" : name, user: "", password: "", error: nil)
    }

    func setUser(_ u: String) { if case let .signIn(n, _, p, _) = step { step = .signIn(name: n, user: u, password: p, error: nil) } }
    func setPassword(_ p: String) { if case let .signIn(n, u, _, _) = step { step = .signIn(name: n, user: u, password: p, error: nil) } }

    func signIn() {
        guard case let .signIn(n, user, password, _) = step else { return }
        let again: (String) -> Void = { [weak self] e in self?.step = .signIn(name: n, user: user, password: password, error: e) }
        launch {
            self.step = .working(S.s("set_b_jf_connecting"))
            if self.type == .stremio {
                let u = user.trimmingCharacters(in: .whitespacesAndNewlines)
                // House TV: an add-on address in the email box needs no account or password.
                if isStremioAddonList(u) {
                    do { try await self.stremioSignedIn(u, name: "Stremio add-ons", server: "addons:\(stableHash(u))") }
                    catch let e as StremioError { again(e.message) }
                    return
                }
                let key: String
                do { key = try await StremioAuth().withPassword(email: u, password: password) } catch let e as StremioError { again(e.message); return }
                try await self.stremioSignedIn(key, name: "Stremio", server: "https://api.strem.io")
                return
            }
            let c: JellyfinCredentials
            do { c = try await self.device.jellyfinAuth(emby: self.type == .emby).withPassword(self.base, user: user, password: password) }
            catch let e as MediaServerError where e.isWrongLogin { again(S.s("set_b_jf_wrong_login")); return }
            try await self.jellyfinSignedIn(c)
        }
    }

    // MARK: libraries → add

    private func libraries(_ a: MediaServerAccount) {
        let (p, s) = a.provider()
        step = .libraries(name: a.name, libs: a.libraries.map { (key: $0.id, title: $0.title, kind: $0.kind) }, skip: a.defaultSkip,
                          provider: p, secret: s)
    }

    func toggle(_ key: String) {
        guard case let .libraries(n, libs, skip, p, s) = step else { return }
        step = .libraries(name: n, libs: libs, skip: skip.contains(key) ? skip.subtracting([key]) : skip.union([key]), provider: p, secret: s)
    }

    func add() {
        guard case let .libraries(_, _, skip, p0, s) = step, let app else { return }
        var p = p0
        p.skipLibraries = Array(skip).sorted()
        launch {
            self.step = .adding("")
            await app.add(p, s, select: false)
            let movies = (try? app.store?.vodCategories(provider: p.id, kind: .movie))?.reduce(0) { $0 + $1.count } ?? 0
            let series = (try? app.store?.vodCategories(provider: p.id, kind: .series))?.reduce(0) { $0 + $1.count } ?? 0
            if movies + series == 0, let err = app.lastError {
                app.remove(p) // no half-added server
                self.step = .failed(err)
            } else {
                self.step = .done("\(S.s("set_a_kind_movies")): \(movies) · \(S.s("set_a_kind_series")): \(series)")
            }
        }
    }
}

/// Kotlin String.hashCode, so a Stremio add-on list gets the same "addons:" address as on Android.
func stableHash(_ s: String) -> Int32 {
    var h: Int32 = 0
    for u in s.utf16 { h = h &* 31 &+ Int32(u) }
    return h
}
