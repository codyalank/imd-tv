import Foundation
import UIKit
import IMDKit

/// Settings › Backup & sync › Sync (data/sync/SyncManager.kt on the app side): this Apple TV as a master (serves its
/// playlists, logins and settings to paired boxes over Bonjour `_imdtv-sync._tcp`) or a follower (mirrors a master,
/// Android or Apple TV). Byte-compatible with the Android app.
@MainActor
final class AppSync: ObservableObject {
    let manager: SyncManager
    @Published private(set) var state = SyncState()
    @Published private(set) var problem: String?
    @Published private(set) var pulling = false
    /// Masters on the network while the follower's list is open.
    @Published private(set) var found: [FoundSyncBox] = []
    private var shownPairing: Pairing?
    private var browsing: SyncBrowse?
    private var lastPull = Date.distantPast

    /// This box as other boxes list it: the House room name when there is one.
    static var boxName: String { HousePrefs().roomName.map { "House TV (\($0))" } ?? "House TV" }

    init(app: AppModel) {
        let a = WeakApp(app)
        manager = SyncManager(boxName: Self.boxName, snapshot: {
            try await MainActor.run {
                guard let app = a.app else { throw SourceError(.badResponse, "App closed") }
                let ps = app.providers.compactMap { p in app.secret(p).map { (provider: p, secret: $0) } }
                return SyncSnapshot.make(providers: ps, settings: BSettings.of(app.settings), active: app.currentId) { p, b in app.exportEdits(p, into: &b) }
            }
        }, mirror: { snap in
            guard let app = await a.get() else { return [] }
            let plan = await MainActor.run {
                SyncMirrorPlan.make(snap, existing: app.providers.compactMap { p in app.secret(p).map { (provider: p, secret: $0) } },
                                    active: app.currentId)
            }
            return await app.applyMirror(plan)
        })
        var st = SyncManager.Strings()
        st.aBox = S.s("set_b_a_box")
        st.pairAgain = S.s("set_b_pair_again")
        let unreachable = S.s("set_b_unreachable", "%@"), notCopied = S.s("set_b_not_copied", "%@")
        let noLonger = S.s("set_b_no_longer_allows", "%@"), failed = S.s("set_b_sync_failed", "%@")
        st.unreachable = { unreachable.replacingOccurrences(of: "%@", with: $0) }
        st.notCopied = { notCopied.replacingOccurrences(of: "%@", with: $0) }
        st.noLongerAllows = { noLonger.replacingOccurrences(of: "%@", with: $0) }
        st.failed = { failed.replacingOccurrences(of: "%@", with: $0) }
        manager.strings = st
        manager.onChange = { [weak self] in Task { @MainActor in self?.refresh() } }
        refresh()
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.foreground() }
        }
    }

    func start() async {
        await manager.start()
        if state.role == .FOLLOWER { await pull(force: false) }
        refresh()
    }

    /// Back to the app: a master restarts its server, a follower pulls (at most every 10 minutes; Android: also every 6 h).
    private func foreground() async {
        if state.role == .FOLLOWER, Date().timeIntervalSince(lastPull) < 600 { return }
        lastPull = Date()
        await manager.onForeground()
    }

    private func refresh() {
        state = manager.state
        problem = manager.problem
        pulling = manager.pulling
        // Master: a follower asked to pair — its code goes over every screen until used, cancelled or expired.
        let p = manager.pairing
        if p !== shownPairing {
            shownPairing = p
            if let p, p.open { showPairing(p) }
        }
    }

    private func showPairing(_ p: Pairing) {
        Menus.shared.show(MenuSpec(title: S.s("set_b_allow_follower", p.followerName) + "\n" + S.s("set_b_pair_code_prompt", p.followerName), items: [
            .init(label: p.code.map(String.init).joined(separator: " "), enabled: false) {},
            .init(label: S.s("set_b_cancel")) { [weak self] in self?.cancelPairing(p); Menus.shared.close() },
        ], focus: 1, onDismiss: { [weak self] in self?.cancelPairing(p) }))
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(PAIR_MS) * 1_000_000)
            if self?.manager.pairing === p { Menus.shared.close() }
        }
    }

    /// The pairing can't be cleared from outside: spend its guesses, so the code stops working at once.
    private func cancelPairing(_ p: Pairing) { while p.open { _ = p.tryCode("") } }

    func setRole(_ r: SyncRole) async {
        found = []; stopBrowsing()
        await manager.setRole(r)
        refresh()
    }

    func removeFollower(_ id: String) { manager.removeFollower(id); refresh() }
    func forgetMaster() { manager.forgetMaster(); refresh() }

    func pull(force: Bool) async {
        lastPull = Date()
        pulling = true
        await manager.pull(force: force)
        refresh()
    }

    func startBrowsing() {
        stopBrowsing()
        found = []
        browsing = manager.browse { [weak self] list in
            Task { @MainActor in self?.found = list.sorted { $0.name < $1.name } }
        }
    }

    func stopBrowsing() { browsing?.cancel(); browsing = nil }

    func hello(_ b: FoundSyncBox) async -> Bool { await manager.hello(b) }
    func pair(_ b: FoundSyncBox, code: String, pullNow: Bool = true) async -> Bool {
        let ok = await manager.pair(b, code: code, pullNow: pullNow)
        refresh()
        return ok
    }
}

/// The app, weakly, for background callbacks (SyncManager, StalkerLinks).
final class WeakApp: @unchecked Sendable {
    weak var app: AppModel?
    init(_ a: AppModel) { app = a }
    @MainActor func get() -> AppModel? { app }
    /// A saved playlist and its login, by id (StalkerLinks.Lookup).
    @MainActor func provider(_ id: String) -> (Provider, ProviderSecret)? {
        guard let a = app, let p = a.providers.first(where: { $0.id == id }), let s = a.secret(p) else { return nil }
        return (p, s)
    }
}
