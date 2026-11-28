import AVFoundation
import HouseChannelKit
import UIKit
import VideoToolbox

final class HousePlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// This TV as a House Channel room: plays the house channel and keeps it in sync. Port of the House Channel tvOS
/// app's PlayerViewController (sync logic unchanged); its overlays are drawn by HouseScreen from `ui`, and the keys
/// arrive from HouseScreen (the app has one key surface). Online only while `active`, on screen and in the foreground.
final class HouseRoomController: UIViewController {
    let prefs = HousePrefs()
    private let playerView = HousePlayerView()
    let ui: HouseUi
    private let ticker = SportsTicker()
    private var tickerHeight: NSLayoutConstraint!
    private let snap = SnapPlayer()

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    // ---- session state ----
    private var sessionTask: Task<Void, Never>?
    private var client: RelayClient?
    private var player: AVPlayer?
    private var playerObs: [NSKeyValueObservation] = []
    private var itemObs: [NSKeyValueObservation] = []
    private var events: EventsConnection?
    private var loadTask: Task<Void, Never>?
    private var switchHide: Task<Void, Never>?
    private var infoHide: Task<Void, Never>?

    private var channel: HouseChannelKit.Channel?
    private var generation = -1
    private var movieVariants: [String] = []   // the playing movie's pictures; empty on TV channels
    private var roomVariant: String?            // which picture the relay assigned this room
    private var vod: VodInfo?                   // movie state: paused / next up (nil = no movie)
    private var countdownTask: Task<Void, Never>?
    private var houseDelayMs: Double?
    private var offsetMs = 0.0
    private var clockOffsetMs: Double?
    private var clockRttMs: Double?
    private var clockAtMono = 0.0
    private var relayReachable = false
    private var relayDetail = ""
    private var eventsUp = false
    private var streamWanted = false
    private var snapHost: String?
    private var snapPort = 1704
    private var lastSync: (err: Double, latency: Double, rate: Double)?
    private var lastError: String?
    private var lastReloadAt: Int64 = 0
    private var lastSeekAt: Int64 = 0
    /// Set after a (re)load or rebuffer: the next correction seeks straight to the house target.
    private var needsSnap = true
    /// True from our own seek until playback resumes, so the seek's rebuffer doesn't re-arm a snap.
    private var seekInFlight = false
    /// Measure the error once playback resumes after a seek, to tune `seekLead`.
    private var checkResidual = false
    private var snapsInARow = 0
    private var targetAtSeek: Double?
    private let seekLead = SeekLead()
    private let governor = RateGovernor()
    private var lastTickPos = Int64.min
    private let stall = StallDetector()
    private var currentRate = 1.0
    /// True while loadStream() waits for the playlist; the stall detector leaves it alone.
    private var loading = false
    private var loadToken = 0
    private var lastDiagAt: Int64 = 0
    private var diagPrev: (mono: Double, pos: Double, pdt: Double)?
    /// Debug: HC_RATE=1 re-enables PI rate control. Off by default: tvOS AVPlayer doesn't honour
    /// fine rates (asked 1.048x, measured 0.977-1.021x), which made playback lurch and skip.
    private let useRate = ProcessInfo.processInfo.environment["HC_RATE"] == "1"
    /// Debug: HC_FIXED_RATE=0.998 plays at that rate all the time (seek-only correction still runs).
    /// Debug: HC_NO_SEEK=1 turns off seek-only correction (measure the raw played rate).
    private static let noSeek = ProcessInfo.processInfo.environment["HC_NO_SEEK"] == "1"
    private let trim = RateTrim()
    /// HC_TRIM=1: experimental speed trim. Off by default: on 2026-11-26 it changed the rate ~1/s
    /// and the TV lost time (FOX, PDT/media exactly 1.0, trim pinned at +1% and still fell behind
    /// ~25 ms/s). Suspect: each tvOS rate change costs playback time. Measure that before re-enabling.
    private static let trimOn = ProcessInfo.processInfo.environment["HC_TRIM"] == "1"
    private static let fixedRate: Double? = ProcessInfo.processInfo.environment["HC_FIXED_RATE"].flatMap(Double.init)
    private static let pitch: AVAudioTimePitchAlgorithm =
        ProcessInfo.processInfo.environment["HC_PITCH"] == "varispeed" ? .varispeed : .timeDomain
    private var snapBand: Double { useRate ? SyncController.snapMs : SeekOnly.bandMs }

    /// Set by HouseScreen once the room is named; false takes the room offline.
    var active = false { didSet { if active != oldValue { active ? startSession() : stopSession() } } }
    private var foreground = true
    private var observers: [NSObjectProtocol] = []

    init(ui: HouseUi) {
        self.ui = ui
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Every 10 s: what AVPlayer says about stalls, dropped frames and bandwidth.
    private func logDiag(_ item: AVPlayerItem, err: Double, latency: Double) {
        let mono = monoMs(), pos = CMTimeGetSeconds(item.currentTime()) * 1000
        let pdt = (item.currentDate()?.timeIntervalSince1970 ?? 0) * 1000
        if let d = diagPrev {
            let dt = mono - d.mono
            houseLog.notice("measure: pos rate \(String(format: "%.4f", (pos - d.pos) / dt), privacy: .public) pdt rate \(String(format: "%.4f", (pdt - d.pdt) / dt), privacy: .public) player.rate \(self.player?.rate ?? -1) pdt-pos drift \(Int((pdt - d.pdt) - (pos - d.pos))) ms over \(Int(dt)) ms")
        }
        diagPrev = (mono, pos, pdt)
        let ev = item.accessLog()?.events.last
        let buf = item.loadedTimeRanges.last?.timeRangeValue
        let ahead = buf.map { CMTimeGetSeconds(CMTimeAdd($0.start, $0.duration)) - CMTimeGetSeconds(item.currentTime()) } ?? -1
        houseLog.notice("diag err \(Int(err)) lat \(Int(latency)) rate \(String(format: "%.3f", self.currentRate), privacy: .public) stalls \(ev?.numberOfStalls ?? -1) dropped \(ev?.numberOfDroppedVideoFrames ?? -1) observedKbps \(Int((ev?.observedBitrate ?? 0) / 1000)) indicatedKbps \(Int((ev?.indicatedBitrate ?? 0) / 1000)) bufferedAhead \(String(format: "%.1f", ahead), privacy: .public)s lead \(Int(self.seekLead.leadMs))")
        for e in item.errorLog()?.events.suffix(2) ?? [] {
            houseLog.notice("errlog \(e.errorStatusCode) \(e.errorDomain, privacy: .public) \(e.errorComment ?? "", privacy: .public)")
        }
    }

    private var infoOpen: Bool { ui.infoOpen }

    // MARK: lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        playerView.frame = view.bounds
        playerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        playerView.playerLayer.videoGravity = .resizeAspect
        playerView.backgroundColor = .black
        view.addSubview(playerView)
        // house ticker message: top edge, above the video, under the info/settings overlays
        ticker.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(ticker, aboveSubview: playerView)
        tickerHeight = ticker.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            ticker.topAnchor.constraint(equalTo: view.topAnchor),
            ticker.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            ticker.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tickerHeight,
        ])
        ticker.onHeight = { [weak self] h in self?.tickerHeight.constant = h }
        showState("Connecting…", "")

        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.foreground = false; self?.stopSession() }
            },
            nc.addObserver(forName: UIScene.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.foreground = true; self?.startSession() }
            },
        ]
        // the house's own sound (the app's player set this up too, but House mustn't depend on it)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            houseLog.error("audio session setup failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startSession()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopSession()
    }

    private func startSession() {
        guard sessionTask == nil, active, foreground, isViewLoaded, view.window != nil else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        ticker.start()                                     // scores come from ESPN, not the relay
        sessionTask = Task { [weak self] in
            guard let self else { return }
            if self.prefs.roomName == nil { self.prefs.roomName = "Apple TV" }   // HouseScreen names the room first
            guard let c = await self.resolveServer() else { return }
            self.client = c
            self.buildPlayer()
            await withTaskGroup(of: Void.self) { g in
                g.addTask { await self.clockLoop(c) }
                g.addTask { await self.eventsLoop(c) }
                g.addTask { await self.statusLoop(c) }
                g.addTask { await self.tickLoop() }
                g.addTask { await self.reportLoop() }
                g.addTask { await self.tickerLoop(c) }
            }
        }
    }

    func stopSession() {
        UIApplication.shared.isIdleTimerDisabled = false
        countdownTask?.cancel(); countdownTask = nil
        ui.banner = nil
        snap.stop()
        sessionTask?.cancel(); sessionTask = nil
        loadTask?.cancel(); loadTask = nil
        events?.close(); events = nil
        playerObs.removeAll(); itemObs.removeAll()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        playerView.playerLayer.player = nil
        client = nil
        channel = nil
        generation = -1
        streamWanted = false
        lastSync = nil
        eventsUp = false
        ticker.stop()
    }

    func restartSession() {
        stopSession()
        startSession()
    }

    /// false if the task was cancelled.
    private func sleepMs(_ ms: Int64) async -> Bool {
        do { try await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000); return true } catch { return false }
    }

    private func nowMs() -> Int64 { Int64(monoMs()) }

    /// Override if set; else the codylab.net name, then CT129 direct. Retries with backoff.
    private func resolveServer() async -> RelayClient? {
        let backoff = Backoff()
        while !Task.isCancelled {
            let override = prefs.serverOverride
            showState("Connecting…", override ?? HousePrefs.defaultServer)
            let candidates = override.map { [$0] } ?? [HousePrefs.defaultServer, HousePrefs.fallbackServer]
            for url in candidates {
                let c = RelayClient(base: url, session: session)
                do {
                    let st = try await c.status()
                    relayReachable = true
                    client = c
                    houseLog.info("relay at \(url, privacy: .public)")
                    applyStatus(st)
                    return c
                } catch {
                    relayDetail = "\(url): \(error)"
                    houseLog.warning("relay probe failed: \(self.relayDetail, privacy: .public)")
                }
            }
            relayReachable = false
            let d = backoff.nextDelayMs()
            showState("Can't reach the relay", "\(relayDetail)\nRetrying in \(d / 1000) s")
            if !(await sleepMs(d)) { return nil }
        }
        return nil
    }

    // MARK: player

    private func buildPlayer() {
        let p = AVPlayer()
        p.automaticallyWaitsToMinimizeStalling = true
        p.allowsExternalPlayback = false
        p.preventsDisplaySleepDuringVideoPlayback = true
        playerObs = [
            p.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
                DispatchQueue.main.async { self?.onTimeControl(p.timeControlStatus) }
            },
        ]
        player = p
        playerView.playerLayer.player = p
        updateMusic()
        if streamWanted { loadStream() }
    }

    private func onTimeControl(_ s: AVPlayer.TimeControlStatus) {
        let reason = player?.reasonForWaitingToPlay?.rawValue ?? "-"
        houseLog.notice("player: \(s == .playing ? "playing" : s == .paused ? "paused" : "WAITING", privacy: .public) reason \(reason, privacy: .public) seekInFlight \(self.seekInFlight)")
        switch s {
        case .waitingToPlayAtSpecifiedRate:
            if !seekInFlight { needsSnap = true }
        case .playing:
            seekInFlight = false
        default: break
        }
        updateStateBox()
    }

    /// (Re)load the HLS item for the current ingest once its playlist exists.
    private func loadStream() {
        streamWanted = true
        trim.forget()                           // new source: relearn its speed
        guard let c = client, let p = player else { return }
        loadTask?.cancel()
        loadToken += 1
        let token = loadToken
        loading = true
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.loadToken == token { self.loading = false } }
            self.updateStateBox()
            var waited = 0
            while !(await c.playlistReady()), waited < 60 {
                if !(await self.sleepMs(500)) { return }
                waited += 1
            }
            if Task.isCancelled { return }
            if waited >= 60 { houseLog.warning("playlist still not ready after 30 s; loading anyway") }
            let item = AVPlayerItem(url: c.playlistURL)
            // the sync loop owns position and speed
            // HC_PITCH=varispeed: rate by resampling (pitch moves with it). Under test because
            // .timeDomain didn't deliver the asked rate on tvOS 27 (0.977-1.021x for 1.035-1.05x).
            item.audioTimePitchAlgorithm = Self.pitch
            houseLog.info("rate control \(self.useRate ? "on" : "off", privacy: .public), pitch \(Self.pitch.rawValue, privacy: .public)")
            item.automaticallyPreservesTimeOffsetFromLive = false
            self.itemObs = [
                item.observe(\.status, options: [.new]) { [weak self] it, _ in
                    guard it.status == .failed else { return }
                    let msg = it.error.map { "\(($0 as NSError).domain) \(($0 as NSError).code): \($0.localizedDescription)" } ?? "unknown"
                    DispatchQueue.main.async { self?.onItemFailed(msg) }
                },
            ]
            NotificationCenter.default.addObserver(self, selector: #selector(self.itemFailedToEnd(_:)),
                                                   name: .AVPlayerItemFailedToPlayToEndTime, object: item)
            self.setRate(1)
            self.needsSnap = true
            self.governor.reset(keepDrift: false)   // new ingest: the channel's drift is unknown again
            self.snapsInARow = 0
            self.seekInFlight = false
            p.replaceCurrentItem(with: item)
            p.play()
            self.stall.reset(nowMs: self.nowMs())
            self.updateStateBox()
        }
    }

    @objc private func itemFailedToEnd(_ n: Notification) {
        let e = (n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "unknown"
        DispatchQueue.main.async { self.onItemFailed("failed to play: \(e)") }
    }

    private func onItemFailed(_ msg: String) {
        lastError = msg
        houseLog.error("player error: \(msg, privacy: .public)")
        updateStateBox()
        Task { [weak self] in
            guard let self, await self.sleepMs(2_000), self.streamWanted else { return }
            self.reload("player error")
        }
    }

    private func stopStream() {
        streamWanted = false
        loadTask?.cancel()
        loadToken += 1
        loading = false
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        lastSync = nil
    }

    private func reload(_ why: String) {
        let now = nowMs()
        if now - lastReloadAt < 3_000 { return }
        lastReloadAt = now
        houseLog.warning("rebuilding player item: \(why, privacy: .public)")
        loadStream()
    }

    private func setRate(_ r: Double) {
        guard let p = player else { return }
        currentRate = r
        let applied = Float(Self.fixedRate ?? r)
        p.defaultRate = applied
        if p.timeControlStatus != .paused { p.rate = applied }
    }

    private func serverNowMs() -> Double? { clockOffsetMs.map { monoMs() + $0 } }

    // MARK: loops

    private func clockLoop(_ c: RelayClient) async {
        var n = ClockMath.startupSamples
        while !Task.isCancelled {
            if let s = await c.syncClock(n) {
                clockOffsetMs = s.offsetMs
                clockRttMs = s.rttMs
                clockAtMono = monoMs()
                n = ClockMath.resyncSamples
                if !(await sleepMs(Int64(ClockMath.resyncIntervalMs))) { return }
            } else {
                houseLog.warning("clock sync failed; \(self.clockOffsetMs == nil ? "playing unsynced" : "keeping last offset", privacy: .public)")
                if !(await sleepMs(5_000)) { return }
            }
        }
    }

    private func eventsLoop(_ c: RelayClient) async {
        let backoff = Backoff()
        while !Task.isCancelled {
            let conn = EventsConnection(client: c)
            events = conn
            do {
                for try await text in conn.messages(hello: RelayProtocol.hello(roomId: prefs.roomId, name: prefs.roomName ?? "Apple TV",
                                                                                 caps: Self.displayCaps())) {
                    if !eventsUp { eventsUp = true; backoff.reset() }
                    do {
                        if let ev = try RelayProtocol.parseEvent(text) { onEvent(ev) }
                    } catch {
                        houseLog.error("bad event from relay: \(String(describing: error), privacy: .public)")
                    }
                }
                houseLog.warning("events socket closed")
            } catch {
                houseLog.warning("events socket closed: \(error.localizedDescription, privacy: .public)")
            }
            conn.close()
            if events === conn { events = nil }
            eventsUp = false
            if !(await sleepMs(backoff.nextDelayMs())) { return }
        }
    }

    /// Long-polls /api/ticker. The relay answers every TV's poll the moment a message is posted, so
    /// arrival time (less the relay-reported age, for a TV that joins late) is the shared start.
    private func tickerLoop(_ c: RelayClient) async {
        let backoff = Backoff(startMs: 5_000, maxMs: 60_000)
        var since: Int64?
        while !Task.isCancelled {
            do {
                var req = URLRequest(url: c.url(TickerProtocol.pollPath(since: since)))
                req.timeoutInterval = 40                       // relay holds the poll up to 25 s
                let (d, resp) = try await session.data(for: req)
                let received = monoMs()
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { throw ProtocolError("ticker: HTTP \(code)") }
                let st = try TickerProtocol.parse(d)
                if st.version != since {
                    since = st.version
                    ticker.show(st.message, startMono: received - (st.message?.elapsedMs ?? 0))
                    if let m = st.message { houseLog.info("ticker message: \(m.text, privacy: .public)") }
                }
                backoff.reset()
            } catch {
                if Task.isCancelled { return }
                houseLog.warning("ticker poll failed: \(String(describing: error), privacy: .public)")
                if !(await sleepMs(backoff.nextDelayMs())) { return }
            }
        }
    }

    private func statusLoop(_ c: RelayClient) async {
        while !Task.isCancelled {
            if !(await sleepMs(channel == nil || !relayReachable ? 5_000 : 10_000)) { return }
            do {
                let st = try await c.status()
                relayReachable = true
                applyStatus(st)
            } catch {
                relayReachable = false
                relayDetail = String(describing: error)
                houseLog.warning("status poll failed: \(self.relayDetail, privacy: .public)")
                updateStateBox()
            }
        }
    }

    private func tickLoop() async {
        while !Task.isCancelled {
            if !(await sleepMs(Int64(SyncController.tickMs))) { return }
            tick()
        }
    }

    private func reportLoop() async {
        while !Task.isCancelled {
            if !(await sleepMs(2_000)) { return }
            guard let e = events, eventsUp else { continue }
            if let s = lastSync {
                e.send(RelayProtocol.report(syncErrMs: s.err, latencyMs: s.latency, rate: s.rate))
            } else {
                e.send("ping")
            }
        }
    }

    // MARK: sync

    private func positionMs(_ item: AVPlayerItem) -> Int64? {
        let t = item.currentTime()
        guard t.isNumeric else { return nil }
        return Int64(t.seconds * 1000)
    }

    private func tick() {
        guard let p = player else { return }
        let now = nowMs()
        let item = p.currentItem
        let pos = item.flatMap(positionMs) ?? -1
        if streamWanted, !loading,
           stall.update(nowMs: now, positionMs: pos, shouldBePlaying: item != nil && p.timeControlStatus != .paused) {
            lastError = "stalled > 10 s"
            reload("stalled")
            stall.reset(nowMs: now)
        }
        let isPlaying = p.timeControlStatus == .playing
        if isPlaying { trim.playing(rate: currentRate, nowMs: now) }
        if isPlaying, let item, let serverNow = serverNowMs(), let date = item.currentDate(), let hd = houseDelayMs {
            let played = date.timeIntervalSince1970 * 1000
            let latency = SyncController.latencyMs(serverNowMs: serverNow, playedWallClockMs: played)
            let err = SyncController.errMs(latencyMs: latency, houseDelayMs: hd, offsetMs: offsetMs)
            let advanced = pos != lastTickPos
            lastTickPos = pos
            let correction = governor.update(errMs: err, advanced: advanced, nowMs: now)
            let m = governor.medianErrMs
            if checkResidual, let m {
                checkResidual = false
                // only learn from seeks whose target held; a moving target isn't rebuffer time
                if targetAtSeek == hd + offsetMs, abs(m) < 1_500 { seekLead.observe(m) }
                if abs(m) > snapBand, snapsInARow < 3 { needsSnap = true } else { snapsInARow = 0 }
            }
            if needsSnap, let m, now - lastSeekAt > 1_500 {
                // rejoin the house in one exact jump instead of drifting back at 1.0-1.05x
                needsSnap = false
                if abs(m) > snapBand {
                    snapsInARow += 1
                    houseLog.notice("snap to house target: err \(Int(m)) ms, lead \(Int(self.seekLead.leadMs)) ms")
                    seekBy(item, m, now)
                    lastSync = (m, latency, 1.0)
                    if infoOpen { renderInfo() }
                    return
                }
                snapsInARow = 0
            }
            if !useRate, !Self.noSeek {
                if let by = SeekOnly.decide(medianErrMs: m, sinceSeekMs: now - lastSeekAt) {
                    houseLog.notice("seek-only: err \(by) ms")
                    seekBy(item, Double(by), now)
                } else if Self.trimOn, advanced, !seekInFlight, now - lastSeekAt > SeekOnly.settleMs {
                    // speed trim for creep and small glides (tvOS honours small rates exactly)
                    let r = trim.update(errMs: err, nowMs: now)
                    if abs(r - currentRate) >= RateTrim.quantum / 2 {
                        houseLog.notice("trim rate \(String(format: "%.4f", r), privacy: .public) err \(Int(self.trim.smoothedErrMs ?? err)) ms")
                        setRate(r)
                    }
                }
            } else { switch correction {
            case .rate(let r)?:
                if r != currentRate {
                    houseLog.notice("rate \(String(format: "%.3f", r), privacy: .public) err \(Int(m ?? err)) ms")
                    setRate(r)
                }
            case .seek(let by)?:
                if now - lastSeekAt > 3_000 {
                    houseLog.notice("seek: sustained err \(by) ms")
                    seekBy(item, Double(by), now)
                }
            case nil: break
            } }
            lastSync = (m ?? err, latency, currentRate)
            if now - lastDiagAt > 10_000 { lastDiagAt = now; logDiag(item, err: m ?? err, latency: latency) }
        } else {
            lastSync = nil
            if houseDelayMs == nil, currentRate != 1 {
                setRate(1)
                governor.reset(keepDrift: false)
            }
        }
        if infoOpen { renderInfo() }
    }


    /// Seek `errMs` (+ = behind) plus the learned rebuffer lead; the residual is measured on resume.
    private func seekBy(_ item: AVPlayerItem, _ errMs: Double, _ now: Int64) {
        lastSeekAt = now
        seekInFlight = true
        checkResidual = true
        targetAtSeek = houseDelayMs.map { $0 + offsetMs }
        governor.reset()
        trim.seeked(errMs: errMs, nowMs: now)    // learn the source speed from what this seek fixed
        setRate(useRate || !Self.trimOn ? 1 : trim.restRate)   // trim: keep the learned speed
        var t = CMTimeAdd(item.currentTime(), CMTime(value: seekLead.jumpMs(errMs), timescale: 1000))
        if let r = item.seekableTimeRanges.last?.timeRangeValue {
            let lo = r.start, hi = CMTimeSubtract(r.end, CMTime(value: 500, timescale: 1000))
            if CMTimeCompare(t, hi) > 0 { houseLog.warning("seek target past the live edge; clamped"); t = hi }
            if CMTimeCompare(t, lo) < 0 { houseLog.warning("seek target before the window; clamped"); t = lo }
        }
        item.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, let p = self.player else { return }
                if p.timeControlStatus == .playing { self.seekInFlight = false }
                if p.rate == 0, self.streamWanted { p.play() }
            }
        }
        stall.reset(nowMs: now)
    }

    // MARK: relay state

    /// What this Apple TV can show, so the relay can give it the 4K HDR or the 1080p picture.
    static func displayCaps() -> [String: Any] {
        let s = UIScreen.main
        let h = max(s.nativeBounds.height, s.currentMode?.size.height ?? 0)
        return ["max_height": Int(h), "hdr": AVPlayer.eligibleForHDRPlayback,
                "hevc": VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)]
    }

    private func applyStatus(_ st: RelayStatus) {
        houseDelayMs = st.houseDelayMs
        movieVariants = st.variants
        let path = RelayProtocol.playlistPath(variants: st.variants, preferred: roomVariant)
        var pathChanged = false
        if let c = client, c.playlistPath != path { c.playlistPath = path; pathChanged = true }
        snapHost = st.snapcastHost
        snapPort = st.snapcastPort
        applyVod(st.vod)
        if let cur = st.current, vod?.paused == true {
            channel = cur                       // paused movie: nothing to load, the box says Paused
            generation = st.generation
        } else if let cur = st.current {
            let changed = st.generation != generation || channel?.name != cur.name || pathChanged
            channel = cur
            if changed || !streamWanted {
                generation = st.generation
                loadStream()
            }
        } else {
            if channel != nil || streamWanted { houseLog.info("house channel is off") }
            channel = nil
            if streamWanted { stopStream() }
        }
        updateMusic()
        updateStateBox()
    }

    /// Music: sound from Snapcast (synced to the ms), picture from the muted HLS.
    private func updateMusic() {
        if channel?.music == true, let host = snapHost {
            snap.start(host: host, port: snapPort, id: prefs.roomId, name: prefs.roomName ?? "Apple TV")
            player?.isMuted = true
        } else {
            snap.stop()
            player?.isMuted = false
        }
    }

    private func onEvent(_ ev: RelayEvent) {
        switch ev {
        case let .switchChannel(name, gen, logo, music, variants):
            movieVariants = variants
            client?.playlistPath = RelayProtocol.playlistPath(variants: variants, preferred: roomVariant)
            if gen != generation {
                generation = gen
                channel = HouseChannelKit.Channel(name: name, logoUrl: logo, music: music)
                showSwitchBanner(name, logo)
                loadStream()
                updateMusic()
            }
        case .stop:
            applyVod(nil)
            channel = nil
            stopStream()
            updateMusic()
        case let .room(id, name, off, variant):
            if id == prefs.roomId {
                offsetMs = off
                if variant != roomVariant {
                    roomVariant = variant
                    let path = RelayProtocol.playlistPath(variants: movieVariants, preferred: variant)
                    if let c = client, path != c.playlistPath, streamWanted {
                        houseLog.info("room picture now \(variant ?? "-", privacy: .public): \(path, privacy: .public)")
                        c.playlistPath = path
                        loadStream()
                    }
                }
                if name != prefs.roomName { prefs.roomName = name }
            }
        case .delay(let target):
            // big moves (first target after a switch) jump once; small bumps ride the rate loop
            if let new = target, houseDelayMs.map({ abs(new - $0) > SyncController.seekMs }) ?? true { needsSnap = true }
            houseDelayMs = target
        case let .error(code, detail):
            lastError = "relay: \(code): \(detail)"
            houseLog.error("relay error \(code, privacy: .public): \(detail, privacy: .public)")
        case .vod(let info):
            applyVod(info)
        case .unknown(let t):
            houseLog.debug("ignoring event type \(t, privacy: .public)")
        }
        updateStateBox()
    }

    /// Paused: drop the stream (the relay stopped ffmpeg; reloading would only spin) and say so.
    /// Next episode countdown: a banner that counts down to the relay's start time.
    private func applyVod(_ info: VodInfo?) {
        vod = info
        if info?.paused == true, streamWanted {
            houseLog.info("movie paused at \(info?.progress ?? "", privacy: .public)")
            stopStream()
        }
        if let up = info?.nextUp, let until = up.countdownUntilMs, !up.needsPick {
            guard countdownTask == nil else { return }
            countdownTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let left = Int(((until - Date().timeIntervalSince1970 * 1000) / 1000).rounded(.up))
                    if left <= 0 { break }
                    self.ui.banner = "Next: \(up.label) in \(left) s"
                    self.ui.bannerLogo = nil
                    self.switchHide?.cancel()
                    guard await self.sleepMs(500) else { return }
                }
                self?.ui.banner = nil
                self?.countdownTask = nil
            }
        } else if let t = countdownTask {
            t.cancel()
            countdownTask = nil
            ui.banner = nil
        }
    }

    // MARK: UI

    private func showState(_ title: String, _ detail: String, busy: Bool = true) {
        let s = HouseUi.StateBox(title: title, detail: detail, busy: busy)
        if ui.state != s { ui.state = s }
    }

    /// Never black-screen: whenever video isn't rendering, say why.
    private func updateStateBox() {
        publish()
        guard client != nil else { return }        // resolveServer() owns the box until connected
        let rendering = streamWanted && player?.currentItem?.status == .readyToPlay && player?.timeControlStatus == .playing
        if rendering || (streamWanted && player?.timeControlStatus == .waitingToPlayAtSpecifiedRate && seekInFlight) {
            if ui.state != nil { ui.state = nil }
        } else if !relayReachable {
            showState("Can't reach the relay", relayDetail)
        } else if let v = vod, v.paused {
            if let up = v.nextUp, up.needsPick {
                showState("Up next: \(up.label)", "Pick a stream on the controller", busy: false)
            } else {
                showState("Paused", "\(v.title) · \(v.progress)", busy: false)
            }
        } else if channel == nil {
            showState("House Channel is off", "Pick a channel on \(client?.displayHost ?? "the relay")", busy: false)
        } else {
            showState("Starting \(channel?.name ?? "")…", lastError ?? "")
        }
    }

    private func showSwitchBanner(_ name: String, _ logo: String?) {
        ui.banner = name
        ui.bannerLogo = nil
        switchHide?.cancel()
        switchHide = Task { [weak self] in
            guard let self else { return }
            if let logo, let img = await self.client?.image(logo) {
                self.ui.bannerLogo = img
            }
            if await self.sleepMs(4_000) { self.ui.banner = nil; self.ui.bannerLogo = nil }
        }
    }

    /// A message in the banner for a few seconds (Android HouseSession.showBanner).
    private func showBanner(_ text: String) {
        ui.banner = text
        ui.bannerLogo = nil
        switchHide?.cancel()
        switchHide = Task { [weak self] in
            guard let self, await self.sleepMs(4_000) else { return }
            self.ui.banner = nil
        }
    }

    func toggleInfo() { infoOpen ? hideInfo() : showInfo() }

    func showInfo() {
        renderInfo()
        ui.infoOpen = true
        bumpInfoTimer()
    }

    func hideInfo() {
        ui.infoOpen = false
        infoHide?.cancel()
    }

    func bumpInfoTimer() {
        infoHide?.cancel()
        infoHide = Task { [weak self] in
            guard let self, await self.sleepMs(15_000) else { return }
            self.ui.infoOpen = false
        }
    }

    /// The bits of session state the SwiftUI panels show.
    private func publish() {
        let name = channel?.name
        if ui.channelName != name { ui.channelName = name }
        if ui.vod != vod { ui.vod = vod }
        let connected = client != nil
        if ui.connected != connected { ui.connected = connected }
    }

    private func renderInfo() {
        let s = lastSync
        ui.infoTitle = "\(prefs.roomName ?? "?") · \(channel?.name ?? "off")"
        ui.syncErrMs = s?.err
        ui.offsetMs = offsetMs

        var rows: [(String, String)] = []
        if let s { rows.append(("Rate", String(format: "%.3f×", s.rate))) } else { rows.append(("Sync", syncBlocker())) }
        rows.append(("House delay", houseDelayMs.map { String(format: "%.2f s", $0 / 1000) } ?? "—"))
        if let s { rows.append(("Latency", String(format: "%.2f s", s.latency / 1000))) }
        rows.append(("Seek lead", "\(Int(seekLead.leadMs)) ms"))
        rows.append(("Clock", clockOffsetMs.map { _ in
            String(format: "RTT %.1f ms · %d s ago", clockRttMs ?? 0, Int((monoMs() - clockAtMono) / 1000))
        } ?? "unsynced"))
        rows.append(("Relay", "\(relayReachable ? "ok" : "unreachable") · events \(eventsUp ? "up" : "down")"))
        rows.append(("Server", client?.displayHost ?? "—"))
        rows.append(("Player", playerStateName()))
        if channel?.music == true { rows.append(("Music", snap.summary)) }
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        rows.append(("Version", v))
        rows.append(("Room id", String(prefs.roomId.prefix(8))))
        if let e = lastError { rows.append(("Last error", e)) }
        ui.infoRows = rows.map { HouseUi.InfoRow(key: $0.0, value: $0.1) }
    }

    private func playerStateName() -> String {
        guard let p = player else { return "—" }
        switch p.timeControlStatus {
        case .playing: return "playing"
        case .paused: return p.currentItem == nil ? "idle" : "paused"
        case .waitingToPlayAtSpecifiedRate:
            return "buffering\(p.reasonForWaitingToPlay.map { " (\($0.rawValue))" } ?? "")"
        @unknown default: return "?"
        }
    }

    private func syncBlocker() -> String {
        if clockOffsetMs == nil { return "Unsynced: no clock" }
        if houseDelayMs == nil { return "waiting for house delay" }
        if player?.timeControlStatus != .playing { return "not playing" }
        return "no PDT yet"
    }

    func signed(_ v: Double) -> String { (v >= 0 ? "+" : "") + String(Int(v.rounded())) }

    func bumpOffset(_ delta: Double) {
        guard let c = client else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                self.offsetMs = try await c.patchRoom(self.prefs.roomId, offsetMs: self.offsetMs + delta).offsetMs
            } catch {
                self.lastError = "offset: \(error)"
                houseLog.error("offset patch failed: \(String(describing: error), privacy: .public)")
            }
            self.renderInfo()
        }
    }

    // MARK: controller (House TV): the remote for the whole house

    /// The relay this room is connected to (nil until resolved).
    var relay: RelayClient? { client }

    /// Runs a relay call for the remote; a failure shows as the last error and in the banner instead of being swallowed.
    func command(_ what: String, _ block: @escaping (RelayClient) async throws -> Void) {
        guard let c = client else { showBanner("Not connected to House Channel yet"); return }
        Task { [weak self] in
            do { try await block(c) } catch {
                guard let self else { return }
                self.lastError = "\(what): \(error)"
                houseLog.error("\(what, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                self.showBanner("\(what) failed: \(error)")
            }
            self?.updateStateBox()
        }
    }

    /// Play/pause the house movie (no-op on a TV channel).
    func togglePause() {
        guard let v = vod else { return }
        command(v.paused ? "resume" : "pause") { try await $0.vodControl(v.paused ? "resume" : "pause") }
    }

    func switchHouse(_ index: Int) { command("switch") { try await $0.switchHouse(index) } }

    func stopHouse() { command("stop") { try await $0.stopHouse() } }

    // MARK: settings

    var tickerPrefs: TickerPrefs { ticker.prefs }
    func tickerChanged() { ticker.settingsChanged() }

    func rename(_ newName: String) {
        guard !newName.isEmpty, newName != prefs.roomName else { return }
        prefs.roomName = newName
        if let c = client {
            Task {
                do { _ = try await c.patchRoom(self.prefs.roomId, name: newName) } catch {
                    self.lastError = "rename: \(error)"
                    houseLog.error("rename failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// nil/empty = the default name, then the direct fallback.
    func changeServer(_ raw: String?) {
        let v = raw?.trimmingCharacters(in: .whitespaces)
        let newServer: String? = (v?.isEmpty ?? true) ? nil : v
        guard newServer != prefs.serverOverride else { return }
        prefs.serverOverride = newServer
        restartSession()
    }
}
