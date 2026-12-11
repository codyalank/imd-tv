import SwiftUI
import Combine
import AVFoundation
import AVKit
import IMDKit

/// What the playing stream is (player/Badges.kt): nil = not known (yet).
/// `measuredFrameRate`: timed from the first frames when the stream doesn't say; for Match frame rate (#100), not the badges.
struct StreamFormats: Equatable {
    var height: Int?; var frameRate: Double?; var audioChannels: Int?; var measuredFrameRate: Double?
    static let unknown = StreamFormats()
}

func resolutionLabel(_ h: Int) -> String { resolutionBadge(h) } // widescreen 4K films badge as 4K (#91)

/// Overlay badges: resolution, frame rate, audio layout — unknowns left out.
func badges(_ f: StreamFormats) -> [String] {
    var out: [String] = []
    if let h = f.height { out.append(resolutionLabel(h)) }
    if let r = f.frameRate { out.append("\(Int(r.rounded())) FPS") }
    switch f.audioChannels { case 1: out.append("MONO"); case 2: out.append("STEREO"); case 6: out.append("5.1"); case 8: out.append("7.1"); default: break }
    return out
}

/// One playback engine: AVPlayer (HLS, MP4: Apple's own decoders, HDR, Dolby) or mpv (raw MPEG-TS, MKV, DTS, the rest).
@MainActor
protocol PlaybackEngine: AnyObject {
    var view: UIView { get }
    func load(_ req: StreamRequest, startMs: Int64)
    func stop()
    func setPaused(_ p: Bool)
    func seek(toMs: Int64)
    var positionMs: Int64 { get }
    var durationMs: Int64? { get }
    /// Match frame rate (#100): the TV mode this stream wants; nil = not known (yet).
    func displayCriteria(fps: Double?) async -> AVDisplayCriteria?
}

/// The app's one player (PlayerManager.kt): the guide preview and full screen show the same stream, so going full
/// screen never restarts it. The video view moves between the preview box and the full-screen page.
@MainActor
final class MediaPlayer: ObservableObject {
    static let shared = MediaPlayer()

    @Published private(set) var buffering = false
    @Published private(set) var formats = StreamFormats.unknown
    @Published private(set) var playingUrl: String?
    @Published private(set) var error: String?
    @Published private(set) var paused = false
    @Published private(set) var positionMs: Int64 = 0
    @Published private(set) var durationMs: Int64?
    @Published private(set) var engineName = ""
    /// Bumped when a stream fails, so screens can show "Can't play".
    @Published private(set) var errorTick = 0
    /// A movie or episode played to its end: its link (PlayerManager.ended; Auto-play next episode, #71).
    let ended = PassthroughSubject<String, Never>()

    /// Holds the current engine's view; screens host it with `PlayerSurface`.
    let host = UIView()
    private var engine: PlaybackEngine?
    private var request: StreamRequest?
    private var triedFallback = false
    private var ticker: Timer?

    init() {
        host.backgroundColor = .black
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let e = engine else { return }
        positionMs = e.positionMs
        durationMs = e.durationMs
        if shifting { shiftTick() }
    }

    // MARK: live pause (#79)

    /// Settings › Playback › Live pause and rewind, in minutes; 0 = off. Applies from the next channel started.
    var timeshiftMinutes = 0 {
        // Switched on or off with a channel playing: going back to that channel starts it again, with or without (53b54c1).
        didSet { if timeshiftMinutes != oldValue, playingUrl != nil, isLive { shiftChanged = true } }
    }
    private var shiftChanged = false
    /// Live pause failed on this stream: it plays without until another is asked for.
    private var shiftBroken = false
    private var isLive = false
    /// The bytes of zapped-from channels' caches that mpv is still removing.
    private var releasing: Int64 = 0
    private var keepCheckedAt: TimeInterval = 0
    private var heldAwake = false

    /// The channel playing can be paused and rewound.
    @Published private(set) var shifting = false
    /// Paused, and how far behind live (whole seconds); nil = no live pause here or nothing kept yet. Twice a second.
    struct ShiftNow: Equatable { var paused: Bool; var behindMs: Int64 }
    @Published private(set) var shift: ShiftNow?
    /// Rewind (-) or fast-forward (+) speed, 0 = none (3714e13: instead of 30 s jumps).
    @Published private(set) var scan = 0
    private var scanAt: Int64?

    private var shiftEngine: MPVEngine? { shifting ? engine as? MPVEngine : nil }

    static func freeBytes() -> Int64 {
        let v = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return Int64(v?.volumeAvailableCapacity ?? 0)
    }

    /// Paused on live pause, the screensaver mustn't take over: the channel is being kept meanwhile.
    private func keepAwake(_ on: Bool) {
        if on == heldAwake { return }
        heldAwake = on
        UIApplication.shared.isIdleTimerDisabled = on
    }

    private func shiftTick() {
        guard let e = shiftEngine, let w = e.shiftWindow() else { shift = nil; return }
        let now = ShiftNow(paused: paused, behindMs: w.behindMs / 1000 * 1000)
        if shift != now { shift = now }
        // The limit follows the stream's own rate once 20 s of it are in, so the minutes asked for are what's kept.
        let t = Date().timeIntervalSince1970
        if t - keepCheckedAt > 15, let rate = w.bytesPerSecond {
            keepCheckedAt = t
            let want = LivePause.keepBytes(minutes: timeshiftMinutes, bytesPerSecond: rate,
                                           room: LivePause.room(free: Self.freeBytes() + e.keepBytes + releasing))
            if want > 0, abs(want - e.keepBytes) > e.keepBytes / 10 {
                NSLog("HouseTV: live pause: %.1f Mbit/s, keeping %lld MB", rate * 8 / 1_000_000, want >> 20)
                e.setKeep(want)
            }
        }
        // Paused for as long as is kept: goes on from there, before the picture's place is dropped.
        if paused, scan == 0, LivePause.mustResume(w, limit: e.keepBytes) { NSLog("HouseTV: live pause: kept all it can, playing on"); setPaused(false) }
        if scan != 0 { scanTick(w) }
    }

    func shiftPause(_ on: Bool) {
        guard shifting else { return }
        stopScan()
        setPaused(on)
    }

    /// Moves the picture by `ms` (- = back), within what is kept; forward at most to live.
    func shiftBy(_ ms: Int64) {
        stopScan()
        guard let e = shiftEngine, let w = e.shiftWindow() else { return }
        e.seek(toMs: w.target(behindMs: w.behindMs - ms))
    }

    func shiftToLive() {
        stopScan()
        guard let e = shiftEngine, let w = e.shiftWindow() else { return }
        e.seek(toMs: w.target(behindMs: 0))
        setPaused(false)
        NSLog("HouseTV: live pause: back to live")
    }

    /// A press of rewind (`dir` -1) or fast-forward (+1): 2x, then 3x, 4x.
    func shiftScan(_ dir: Int) { setScan(LivePause.nextScan(scan, dir)) }

    /// Held: `speed` (signed) until let go, then plays on from there.
    func setScan(_ speed: Int) {
        guard let e = shiftEngine else { return }
        scan = speed
        // Forward plays faster; back can't be played, so it steps back each tick while paused.
        e.setSpeed(speed > 0 ? Double(speed) : 1)
        setPaused(speed < 0)
        // Each step aims from here: one from where the last landed would add up the keyframes it lands on (e8783c0).
        scanAt = speed < 0 ? e.shiftWindow()?.posMs : nil
    }

    private func stopScan() {
        guard scan != 0 else { return }
        scan = 0; scanAt = nil
        shiftEngine?.setSpeed(1)
    }

    private func scanTick(_ w: LivePause.Window) {
        // At live, or at the oldest kept: plays on normally from there.
        if scan > 0 && w.behindMs <= LivePause.liveMs + LivePause.scanTickMs * Int64(scan) || scan < 0 && w.behindMs >= w.mostMs - 5_000 {
            return setScan(0)
        }
        if scan < 0, let at = scanAt {
            let to = max(w.startMs + 1_000, at + Int64(scan) * LivePause.scanTickMs)
            scanAt = to
            shiftEngine?.seekFast(toMs: to)
        }
    }

    /// Match frame rate (#100): what the engine playing wants of the TV.
    func displayCriteria() async -> AVDisplayCriteria? {
        await engine?.displayCriteria(fps: formats.frameRate ?? formats.measuredFrameRate)
    }

    /// Which engine a link starts on. AVPlayer can't open progressive MPEG-TS, MKV, AVI…; mpv takes those.
    static func prefersAV(_ url: String) -> Bool {
        let path = (URL(string: url)?.path ?? url).lowercased()
        let ext = (path as NSString).pathExtension
        if ["m3u8", "mp4", "m4v", "mov", "m4a", "mp3", "aac"].contains(ext) { return true }
        if url.lowercased().contains("m3u8") { return true }
        return false
    }

    /// Links that only become a stream at play time (`stalker://` create_link, `stremio:` add-on lookup); set by AppModel.
    /// `playingUrl` stays the saved link, so screens comparing it keep working.
    var resolveLink: ((String) async throws -> String)?
    private var resolving: Task<Void, Never>?

    static func needsResolving(_ url: String) -> Bool { url.hasPrefix("stalker://") || url.hasPrefix(STREMIO_PLAY) }

    /// `live`: a TV channel (the guide's preview and live full screen). The same channel asked for again (full screen from
    /// the preview, the guide's autoplay after full screen) plays on instead of starting again (PlayerManager.play), so the
    /// picture neither restarts nor loses what live pause kept (#78) — unless live pause was switched meanwhile (53b54c1).
    func play(_ req: StreamRequest, startMs: Int64 = 0, live: Bool = false) {
        if live, isLive, req.url == playingUrl, error == nil, engine != nil || resolving != nil, !shiftChanged {
            if paused { setPaused(false) }
            return
        }
        shiftChanged = false
        shiftBroken = false
        isLive = live
        resolving?.cancel(); resolving = nil
        stopEngine()
        request = req
        triedFallback = false
        playingUrl = req.url
        error = nil
        formats = .unknown
        paused = false
        if Self.needsResolving(req.url), let resolveLink {
            request = nil
            buffering = true
            let saved = req.url
            resolving = Task { [weak self] in
                do {
                    let real = try await resolveLink(saved)
                    guard let self, !Task.isCancelled, self.playingUrl == saved else { return }
                    var r = streamRequest(real, userAgent: req.headers["User-Agent"], login: nil)
                    for (k, v) in req.headers where r.headers[k] == nil { r.headers[k] = v }
                    self.request = r
                    self.start(useAV: Self.prefersAV(r.url), startMs: startMs, shift: true)
                } catch {
                    guard let self, !Task.isCancelled, self.playingUrl == saved else { return }
                    NSLog("HouseTV: link not resolved: %@", "\(error)")
                    self.buffering = false
                    self.error = error.localizedDescription
                    self.errorTick += 1
                }
            }
            return
        }
        start(useAV: Self.prefersAV(req.url), startMs: startMs, shift: true)
    }

    /// `shift`: with Live pause on, a live channel plays on mpv, whose cache holds it (MPVEngine.init); AVPlayer only
    /// rewinds HLS as far as the provider's own playlist reaches, usually under a minute.
    private func start(useAV: Bool, startMs: Int64, shift: Bool = false) {
        guard let req = request else { return }
        var keep: Int64 = 0
        if shift, isLive, timeshiftMinutes > 0, !shiftBroken {
            keep = LivePause.keepBytes(minutes: timeshiftMinutes, bytesPerSecond: nil, room: LivePause.room(free: Self.freeBytes() + releasing))
            if keep == 0 { NSLog("HouseTV: live pause: not enough free storage") }
        }
        let e: PlaybackEngine = keep > 0 ? MPVEngine(owner: self, keepBytes: keep) : useAV ? AVEngine(owner: self) as PlaybackEngine : MPVEngine(owner: self)
        engine = e
        engineName = e is AVEngine ? "AVPlayer" : "mpv"
        shifting = keep > 0
        paused = false // a new engine plays at once
        if keep > 0 { NSLog("HouseTV: live pause: keeping up to %lld MB", keep >> 20) }
        e.view.frame = host.bounds
        e.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(e.view)
        buffering = true
        NSLog("HouseTV: play via %@: %@", engineName, Self.redact(req.url))
        e.load(req, startMs: startMs)
    }

    /// The engine failed to open the stream: try the other engine once, then report.
    func engineFailed(_ e: PlaybackEngine, _ message: String) {
        guard e === engine else { return }
        NSLog("HouseTV: %@ failed: %@", engineName, message)
        if shifting, let req = request {
            // Live pause couldn't keep this stream: it plays without (Android's shiftBroken), on its usual engine first.
            NSLog("HouseTV: live pause: can't be kept, playing without it")
            shiftBroken = true
            stopEngine(keepRequest: true)
            start(useAV: Self.prefersAV(req.url), startMs: 0)
            return
        }
        if !triedFallback, request != nil {
            triedFallback = true
            let wasAV = e is AVEngine
            let pos = e.positionMs
            stopEngine(keepRequest: true)
            start(useAV: !wasAV, startMs: pos)
            return
        }
        buffering = false
        error = message
        errorTick += 1
    }

    func engineBuffering(_ e: PlaybackEngine, _ b: Bool) { if e === engine { buffering = b } }
    func engineEnded(_ e: PlaybackEngine) { if e === engine, let u = playingUrl { ended.send(u) } }
    func engineFormats(_ e: PlaybackEngine, _ f: StreamFormats) { if e === engine { formats = f } }

    func setPaused(_ p: Bool) { engine?.setPaused(p); paused = p; keepAwake(p && shifting) }
    func togglePause() { setPaused(!paused) }
    func seek(toMs: Int64) { engine?.seek(toMs: max(0, toMs)) }
    func seek(byMs: Int64) { if let e = engine { e.seek(toMs: max(0, e.positionMs + byMs)) } }

    private func stopEngine(keepRequest: Bool = false) {
        stopScan()
        if let m = engine as? MPVEngine, m.keepBytes > 0 {
            // Its cache file goes when mpv has shut down (off the main thread): until then it still counts as free (1d09a5c).
            let b = m.keepBytes
            releasing += b
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.releasing -= b }
        }
        shifting = false; shift = nil; keepCheckedAt = 0; keepAwake(false)
        engine?.stop()
        engine?.view.removeFromSuperview()
        engine = nil
        if !keepRequest { request = nil }
    }

    func stop() {
        resolving?.cancel(); resolving = nil
        stopEngine()
        isLive = false
        paused = false; keepAwake(false)
        playingUrl = nil
        buffering = false
        formats = .unknown
        positionMs = 0; durationMs = nil
    }

    /// The link for logs, without the login part (path segments 2 and 3 of an Xtream link, query values).
    static func redact(_ url: String) -> String {
        guard var c = URLComponents(string: url) else { return "?" }
        c.query = nil
        let segs = c.path.split(separator: "/")
        if segs.count >= 4 { c.path = "/" + ([String(segs[0]), "…", "…"] + segs.dropFirst(3).map(String.init)).joined(separator: "/") }
        return c.string ?? "?"
    }
}

/// Hosts the shared player's video view (preview box or full screen).
struct PlayerSurface: UIViewRepresentable {
    var fill = false
    func makeUIView(context: Context) -> UIView {
        let v = HostContainer()
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        let host = MediaPlayer.shared.host
        if host.superview !== v {
            host.removeFromSuperview()
            host.frame = v.bounds
            host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            v.addSubview(host)
        }
        host.contentMode = fill ? .scaleAspectFill : .scaleAspectFit
    }
    static func dismantleUIView(_ v: UIView, coordinator: ()) {
        // Another surface may have taken the host already.
        if MediaPlayer.shared.host.superview === v { MediaPlayer.shared.host.removeFromSuperview() }
    }

    final class HostContainer: UIView {
        override func layoutSubviews() { super.layoutSubviews(); subviews.forEach { $0.frame = bounds } }
    }
}

// MARK: - AVPlayer

@MainActor
final class AVEngine: NSObject, PlaybackEngine {
    private let layerView = AVLayerView()
    var view: UIView { layerView }
    private let player = AVPlayer()
    private weak var owner: MediaPlayer?
    private var observers: [NSKeyValueObservation] = []
    private var stallObserver: Any?
    private var endObserver: Any?

    init(owner: MediaPlayer) {
        self.owner = owner
        super.init()
        layerView.playerLayer.player = player
        layerView.playerLayer.videoGravity = .resizeAspect
        player.automaticallyWaitsToMinimizeStalling = true
    }

    func load(_ req: StreamRequest, startMs: Int64) {
        guard let url = URL(string: req.url) else { owner?.engineFailed(self, "Bad link"); return }
        var opts: [String: Any] = [:]
        if !req.headers.isEmpty { opts["AVURLAssetHTTPHeaderFieldsKey"] = req.headers }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: opts))
        observers = [
            item.observe(\.status) { [weak self] item, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if item.status == .failed { self.owner?.engineFailed(self, item.error?.localizedDescription ?? "Playback failed") }
                    if item.status == .readyToPlay { self.readFormats(item); self.logTracks(item) }
                }
            },
            item.observe(\.presentationSize) { [weak self] item, _ in MainActor.assumeIsolated { self?.readFormats(item) } },
            player.observe(\.timeControlStatus) { [weak self] p, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.owner?.engineBuffering(self, p.timeControlStatus == .waitingToPlayAtSpecifiedRate)
                }
            },
        ]
        stallObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self else { return }
                let err = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                self.owner?.engineFailed(self, err?.localizedDescription ?? "Playback stopped")
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.owner?.engineEnded(self) } }
        }
        player.replaceCurrentItem(with: item)
        if startMs > 0 { player.seek(to: CMTime(value: startMs, timescale: 1000)) }
        player.play()
    }

    private func readFormats(_ item: AVPlayerItem) {
        let h = item.presentationSize.height
        var f = StreamFormats()
        if h > 0 { f.height = Int(h) }
        for t in item.tracks {
            guard let at = t.assetTrack else { continue }
            if at.mediaType == .video, at.nominalFrameRate > 0 { f.frameRate = Double(at.nominalFrameRate) }
            if at.mediaType == .audio, let desc = at.formatDescriptions.first {
                let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc as! CMAudioFormatDescription)
                if let n = asbd?.pointee.mChannelsPerFrame, n > 0 { f.audioChannels = Int(n) }
            }
        }
        owner?.engineFormats(self, f)
    }

    func stop() {
        observers.removeAll()
        if let s = stallObserver { NotificationCenter.default.removeObserver(s) }
        if let s = endObserver { NotificationCenter.default.removeObserver(s) }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
    func setPaused(_ p: Bool) { p ? player.pause() : player.play() }
    func seek(toMs: Int64) { player.seek(to: CMTime(value: toMs, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) }
    var positionMs: Int64 { let t = player.currentTime(); return t.isValid ? Int64(t.seconds * 1000) : 0 }
    var durationMs: Int64? {
        guard let d = player.currentItem?.duration, d.isValid, !d.isIndefinite, d.seconds.isFinite else { return nil }
        return Int64(d.seconds * 1000)
    }

    /// Match frame rate (#100): the stream's rate with its video format (which carries HDR), else what the asset itself
    /// asks for (an HLS playlist's FRAME-RATE and VIDEO-RANGE).
    func displayCriteria(fps: Double?) async -> AVDisplayCriteria? {
        guard let item = player.currentItem else { return nil }
        if let fps, fps >= 10, let t = item.tracks.compactMap(\.assetTrack).first(where: { $0.mediaType == .video }),
           let fd = try? await t.load(.formatDescriptions).first {
            return AVDisplayCriteria(refreshRate: Float(fps), formatDescription: fd)
        }
        return try? await item.asset.load(.preferredDisplayCriteria)
    }

    /// The player log lists every audio/video track with its codec (db20f05): shows why a stream starts audio-only.
    private func logTracks(_ item: AVPlayerItem) {
        let tracks = item.tracks.compactMap { t -> String? in
            guard let at = t.assetTrack, at.mediaType == .video || at.mediaType == .audio else { return nil }
            let codec = at.formatDescriptions.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0 as! CMFormatDescription)) } ?? "?"
            return "\(at.mediaType == .video ? "video" : "audio")/\(codec)\(at.languageCode.map { "/" + $0 } ?? "")\(t.isEnabled ? "*" : "")"
        }
        NSLog("HouseTV: AVPlayer tracks %@", tracks.joined(separator: ", "))
    }

    private func fourCC(_ c: FourCharCode) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((c >> $0) & 0xFF) }, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "?"
    }

    /// Exposed for the House tab, which needs AVPlayer's wall-clock date of the frame on screen.
    var avPlayer: AVPlayer { player }
}

final class AVLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
