import Foundation
import Network
import Security

// Port of data/sync/SyncManager.kt: LAN settings sync. A master serves its backup + logins, sealed per follower;
// followers pull it and mirror it (Android: on start, on return to the app and every 6 h — the app schedules those
// and calls `pull()`). Byte-compatible with the Android app, so an Android box and the Apple TV can pair either way.

public enum SyncRole: String, Codable, Sendable { case OFF, MASTER, FOLLOWER }

/// A follower paired with this master. `key` is the hex AES key (the whole state lives in the Keychain).
public struct FollowerBox: Codable, Equatable, Sendable {
    public var id: String, name: String, key: String
    public var lastSynced: Int64?
    public init(id: String, name: String, key: String, lastSynced: Int64? = nil) { self.id = id; self.name = name; self.key = key; self.lastSynced = lastSynced }
}

/// This follower's master. `key` is the hex AES key; `lastHash` the snapshot hash last mirrored.
public struct MasterBox: Codable, Equatable, Sendable {
    public var name: String, host: String
    public var port: Int
    public var followerId: String, key: String
    public var lastSynced: Int64?
    public var lastHash: String?
    public init(name: String, host: String, port: Int, followerId: String, key: String, lastSynced: Int64? = nil, lastHash: String? = nil) {
        self.name = name; self.host = host; self.port = port; self.followerId = followerId; self.key = key
        self.lastSynced = lastSynced; self.lastHash = lastHash
    }
}

/// This box's sync role and pairings. Per box: never in a backup or a snapshot.
public struct SyncState: Codable, Equatable, Sendable {
    public var role: SyncRole = .OFF
    public var followers: [FollowerBox] = []
    public var master: MasterBox? = nil
    public init(role: SyncRole = .OFF, followers: [FollowerBox] = [], master: MasterBox? = nil) {
        self.role = role; self.followers = followers; self.master = master
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = (try? c.decodeIfPresent(SyncRole.self, forKey: .role)) ?? .OFF
        followers = try c.decodeIfPresent([FollowerBox].self, forKey: .followers) ?? []
        master = try c.decodeIfPresent(MasterBox.self, forKey: .master)
    }
}

/// A master found on the network.
public struct FoundSyncBox: Equatable, Hashable, Sendable {
    public var name: String, host: String
    public var port: Int
    public init(name: String, host: String, port: Int) { self.name = name; self.host = host; self.port = port }
}

public protocol SyncStateStore: Sendable {
    func load() -> SyncState
    func save(_ s: SyncState)
}

public final class MemorySyncStateStore: SyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var s: SyncState
    public init(_ s: SyncState = SyncState()) { self.s = s }
    public func load() -> SyncState { lock.lock(); defer { lock.unlock() }; return s }
    public func save(_ s: SyncState) { lock.lock(); self.s = s; lock.unlock() }
}

/// The sync state as one Keychain item (it holds the pairing keys), this-device-only.
public struct KeychainSyncStateStore: SyncStateStore {
    public var service: String, account: String
    public init(service: String = "imdtv.sync", account: String = "sync_state") { self.service = service; self.account = account }

    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] }

    public func load() -> SyncState {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return SyncState() }
        return (try? JSONDecoder().decode(SyncState.self, from: d)) ?? SyncState()
    }

    public func save(_ s: SyncState) {
        guard let d = try? JSONEncoder().encode(s) else { return }
        let attrs: [String: Any] = [kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attrs) { $1 } as CFDictionary, nil)
        }
    }
}

/// Serialises pulls (Android: a Mutex).
actor SyncPullGate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func lock() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func unlock() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
}

/// A running browse; cancel to stop.
public final class SyncBrowse: @unchecked Sendable {
    private let browser: NWBrowser
    init(_ b: NWBrowser) { browser = b }
    public func cancel() { browser.cancel() }
}

public final class SyncManager: @unchecked Sendable {
    /// English strings from strings_set_b.xml; the app may swap in its own.
    public struct Strings: Sendable {
        public var aBox = "A box"
        public var pairAgain = "Pair with the master again"
        public var unreachable: @Sendable (String) -> String = { "\($0) isn't reachable: is it on with IMD TV open?" }
        public var notCopied: @Sendable (String) -> String = { "Not copied: \($0)" }
        public var noLongerAllows: @Sendable (String) -> String = { "\($0) no longer allows this box: choose it again to pair" }
        public var failedStatus: @Sendable (String, Int) -> String = { "Sync failed (\($0) answered \($1))" }
        public var failed: @Sendable (String) -> String = { "Sync failed: \($0)" }
        public init() {}
    }

    public let boxName: String
    public var strings = Strings()
    private let store: SyncStateStore
    private let snapshot: @Sendable () async throws -> SyncSnapshot
    private let mirror: @Sendable (SyncSnapshot) async throws -> [String]
    private let advertise: Bool
    private let lock = NSLock()
    private var server: LocalHTTPServer?
    private var _pairing: Pairing?
    private var _problem: String?
    private var _pulling = false
    private let gate = SyncPullGate()
    /// Called (on any thread) when `state`, `pairing`, `problem` or `pulling` change.
    public var onChange: (@Sendable () -> Void)?

    /// `snapshot`: what this box serves as a master (`SyncSnapshot.make`). `mirror`: applies a pulled snapshot as a
    /// follower (`SyncMirrorPlan`), returning playlists it couldn't copy ("Name (why)"). `advertise`: Bonjour on/off.
    public init(boxName: String, store: SyncStateStore = KeychainSyncStateStore(),
                snapshot: @escaping @Sendable () async throws -> SyncSnapshot,
                mirror: @escaping @Sendable (SyncSnapshot) async throws -> [String], advertise: Bool = true) {
        self.boxName = boxName; self.store = store; self.snapshot = snapshot; self.mirror = mirror; self.advertise = advertise
    }

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    private func changed() { onChange?() }

    public var state: SyncState { locked { store.load() } }
    /// Master: the pairing whose code is on screen.
    public var pairing: Pairing? { locked { _pairing } }
    /// Follower: the last pull's problem, nil when it went fine.
    public var problem: String? { locked { _problem } }
    public var pulling: Bool { locked { _pulling } }
    /// The master's server port (0 when not serving).
    public var serverPort: UInt16 { locked { server?.port ?? 0 } }

    private func edit(_ f: (SyncState) -> SyncState) {
        locked { store.save(f(store.load())) }
        changed()
    }
    private func setProblem(_ p: String?) { locked { _problem = p }; changed() }
    private func setPairing(_ p: Pairing?) { locked { _pairing = p }; changed() }

    /// A new role forgets the old pairings; the master's server follows the role.
    public func setRole(_ r: SyncRole) async {
        edit { $0.role == r ? $0 : SyncState(role: r) }
        await applyRole()
    }
    public func removeFollower(_ id: String) { edit { var s = $0; s.followers.removeAll { $0.id == id }; return s } }
    public func forgetMaster() { edit { var s = $0; s.master = nil; return s } }

    /// Call once at launch: a master starts serving.
    public func start() async { await applyRole() }

    /// The app came to the front: a master restarts its server if it stopped; a follower pulls.
    public func onForeground() async {
        switch state.role {
        case .MASTER: if !(locked { server?.isRunning ?? false }) { stopServer(); await startServer() }
        case .FOLLOWER: await pull()
        case .OFF: break
        }
    }

    private func applyRole() async { if state.role == .MASTER { await startServer() } else { stopServer() } }

    // MARK: Master

    public func startServer(host: String? = nil) async {
        if locked({ server != nil }) { return }
        let svc = advertise ? NWListener.Service(name: boxName + SYNC_SERVICE_SUFFIX, type: SYNC_SERVICE) : nil
        let s = LocalHTTPServer(host: host, service: svc, maxBody: 16 * 1024, timeout: 5) { [weak self] r in
            await self?.handle(r) ?? localHTTPResponse("404 Not Found", ["Content-Length: 0"])
        }
        do { try await s.start(ports: [0]); locked { server = s } } catch { s.stop() }
    }

    public func stopServer() {
        let s: LocalHTTPServer? = locked { let s = server; server = nil; _pairing = nil; return s }
        s?.stop()
        changed()
    }

    private func reply(_ code: String, _ body: Data = Data(), _ extra: [String] = []) -> Data {
        localHTTPResponse(code, ["Content-Length: \(body.count)", "Cache-Control: no-store", "Connection: close"] + extra, body)
    }

    func handle(_ req: LocalHTTPRequest) async -> Data {
        guard let r = parseSyncRequest(req.head) else { return reply("404 Not Found") }
        switch r.path {
        case .hello:
            setPairing(Pairing(syncCleanName(javaURLDecode(r.headers["x-name"] ?? ""), fallback: strings.aBox)))
            return reply("200 OK")
        case .pair:
            guard let p = pairing, p.tryCode(r.headers["x-code"] ?? "") else {
                if let p = pairing, !p.open { setPairing(nil) }
                return reply("403 Forbidden")
            }
            setPairing(nil)
            let id = newFollowerId(), key = newSyncKey().syncHex
            edit { var s = $0; s.followers.append(FollowerBox(id: id, name: p.followerName, key: key)); return s }
            return reply("200 OK", Data("\(id) \(key)".utf8))
        case .snapshot:
            guard let f = state.followers.first(where: { $0.id == r.headers["x-follower"] }), let key = Data(syncHex: f.key), key.count == 32 else {
                return reply("403 Forbidden")
            }
            do {
                let json = try encodeSnapshotData(try await snapshot())
                let hash = SyncCrypto.sha256(json)
                edit { var s = $0; s.followers = s.followers.map { var b = $0; if b.id == f.id { b.lastSynced = syncNowMs() }; return b }; return s }
                if hash == r.headers["x-hash"] { return reply("304 Not Modified") }
                return reply("200 OK", try SyncCrypto.seal(key: key, json), ["Content-Type: application/octet-stream", "X-Hash: \(hash)"])
            } catch { return reply("500 Internal Server Error") }
        }
    }

    // MARK: Follower

    /// Masters advertising on the network (own box left out); `onChange` gets the whole list each time it changes.
    public func browse(_ onChange: @escaping @Sendable ([FoundSyncBox]) -> Void) -> SyncBrowse {
        let b = NWBrowser(for: .bonjour(type: SYNC_SERVICE, domain: nil), using: .tcp)
        let q = DispatchQueue(label: "imdkit.sync.browse")
        var found: [String: FoundSyncBox] = [:] // touched on q only
        let me = boxName
        b.browseResultsChangedHandler = { results, _ in
            let names = Set(results.compactMap { r -> String? in if case let .service(n, _, _, _) = r.endpoint { return n } else { return nil } })
            let before = found.count
            found = found.filter { names.contains($0.key + SYNC_SERVICE_SUFFIX) || names.contains($0.key) }
            if found.count != before { onChange(Array(found.values)) }
            for r in results {
                guard case let .service(name, _, _, _) = r.endpoint else { continue }
                let shown = name.hasSuffix(SYNC_SERVICE_SUFFIX) ? String(name.dropLast(SYNC_SERVICE_SUFFIX.count)) : name
                if shown == me || found[shown] != nil { continue }
                Self.resolve(r.endpoint, queue: q) { hp in
                    guard let hp else { return }
                    found[shown] = FoundSyncBox(name: shown, host: hp.0, port: hp.1)
                    onChange(Array(found.values))
                }
            }
        }
        onChange([])
        b.start(queue: q)
        return SyncBrowse(b)
    }

    /// A service's IPv4 address and port (Android masters serve on their IPv4 LAN address), within 5 s.
    static func resolve(_ ep: NWEndpoint, queue: DispatchQueue, _ done: @escaping ((String, Int)?) -> Void) {
        let params = NWParameters.tcp
        (params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let c = NWConnection(to: ep, using: params)
        var finished = false
        func finish(_ v: (String, Int)?) { if finished { return }; finished = true; c.cancel(); done(v) }
        c.stateUpdateHandler = { st in
            switch st {
            case .ready:
                if case let .hostPort(host, port)? = c.currentPath?.remoteEndpoint {
                    let h: String
                    switch host {
                    case .ipv4(let a): h = "\(a)"
                    case .ipv6(let a): h = "\(a)"
                    case .name(let n, _): h = n
                    @unknown default: h = "\(host)"
                    }
                    finish((h.components(separatedBy: "%")[0], Int(port.rawValue)))
                } else { finish(nil) }
            case .failed, .cancelled: finish(nil)
            default: break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) { finish(nil) }
    }

    /// The master named `name`, found again (its address or port changed), within `timeout`.
    public func find(_ name: String, timeout: TimeInterval = 8) async -> FoundSyncBox? {
        await withCheckedContinuation { (k: CheckedContinuation<FoundSyncBox?, Never>) in
            let once = NSLock(); var done = false
            var handle: SyncBrowse?
            func finish(_ v: FoundSyncBox?) {
                once.lock(); let first = !done; done = true; once.unlock()
                if first { handle?.cancel(); k.resume(returning: v) }
            }
            handle = browse { l in if let f = l.first(where: { $0.name == name }) { finish(f) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    private func request(_ host: String, _ port: Int, _ path: SyncPath, _ headers: [(String, String)]) async throws -> LocalHTTPResponse {
        guard let p = UInt16(exactly: port) else { throw LocalHTTPError("Bad port") }
        let r = try await LocalHTTPClient.request(host: host, port: p, method: path.method, path: path.path, headers: headers)
        return r.status == 200 ? r : LocalHTTPResponse(status: r.status, headers: r.headers, body: Data())
    }

    /// Asks `m` to show a pairing code.
    public func hello(_ m: FoundSyncBox) async -> Bool {
        (try? await request(m.host, m.port, .hello, [("X-Name", javaURLEncode(boxName))]).status) == 200
    }

    /// Sends the code typed in; on success `m` becomes this box's master and a first pull runs.
    /// `pullNow` false: the caller pulls (the first run's loading screen, d1b323e).
    public func pair(_ m: FoundSyncBox, code: String, pullNow: Bool = true) async -> Bool {
        guard let r = try? await request(m.host, m.port, .pair, [("X-Name", boxName), ("X-Code", code)]), r.status == 200 else { return false }
        let parts = String(decoding: r.body, as: UTF8.self).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return false }
        edit { var s = $0; s.master = MasterBox(name: m.name, host: m.host, port: m.port, followerId: parts[0], key: parts[1]); return s }
        setProblem(nil)
        if pullNow { Task { await self.pull() } }
        return true
    }

    /// Pulls and mirrors the master's snapshot; quiet when unchanged. `force`: even if unchanged.
    public func pull(force: Bool = false) async {
        await gate.lock()
        defer { Task { await gate.unlock() } }
        let st = state
        guard st.role == .FOLLOWER, let m = st.master else { return }
        guard let key = Data(syncHex: m.key), key.count == 32 else { setProblem(strings.pairAgain); return }
        locked { _pulling = true }; changed()
        defer { locked { _pulling = false }; changed() }
        let headers = [("X-Follower", m.followerId), ("X-Hash", force ? "" : (m.lastHash ?? ""))]
        var at = m
        var notCopied: String?
        var res = try? await request(m.host, m.port, .snapshot, headers)
        if res == nil {
            // The master's address or port changed (DHCP, app restart): find it again by name.
            guard let f = await find(m.name) else { setProblem(strings.unreachable(m.name)); return }
            at.host = f.host; at.port = f.port
            res = try? await request(f.host, f.port, .snapshot, headers)
        }
        guard let r = res else { setProblem(strings.unreachable(m.name)); return }
        do {
            switch r.status {
            case 304: break
            case 200:
                let snap = try decodeSnapshot(try SyncCrypto.open(key: key, r.body))
                let failed = try await mirror(snap)
                at.lastHash = r.headers["x-hash"]
                if !failed.isEmpty { notCopied = strings.notCopied(failed.joined(separator: ", ")) }
            case 403: setProblem(strings.noLongerAllows(m.name)); return
            default: setProblem(strings.failedStatus(m.name, r.status)); return
            }
        } catch {
            setProblem(strings.failed(error.localizedDescription)); return
        }
        at.lastSynced = syncNowMs()
        edit { var s = $0; if s.master?.followerId == m.followerId { s.master = at }; return s }
        setProblem(notCopied)
    }
}
