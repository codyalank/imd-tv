import SwiftUI
import Combine
import AVFoundation
import IMDKit

/// What the playing stream is (player/Badges.kt): nil = not known (yet).
struct StreamFormats: Equatable {
    var height: Int?; var frameRate: Double?; var audioChannels: Int?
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

    func play(_ req: StreamRequest, startMs: Int64 = 0) {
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
                    self.start(useAV: Self.prefersAV(r.url), startMs: startMs)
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
        start(useAV: Self.prefersAV(req.url), startMs: startMs)
    }

    private func start(useAV: Bool, startMs: Int64) {
        guard let req = request else { return }
        let e: PlaybackEngine = useAV ? AVEngine(owner: self) : MPVEngine(owner: self)
        engine = e
        engineName = useAV ? "AVPlayer" : "mpv"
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

    func setPaused(_ p: Bool) { engine?.setPaused(p); paused = p }
    func togglePause() { setPaused(!paused) }
    func seek(toMs: Int64) { engine?.seek(toMs: max(0, toMs)) }
    func seek(byMs: Int64) { if let e = engine { e.seek(toMs: max(0, e.positionMs + byMs)) } }

    private func stopEngine(keepRequest: Bool = false) {
        engine?.stop()
        engine?.view.removeFromSuperview()
        engine = nil
        if !keepRequest { request = nil }
    }

    func stop() {
        resolving?.cancel(); resolving = nil
        stopEngine()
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
                    if item.status == .readyToPlay { self.readFormats(item) }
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

    /// Exposed for the House tab, which needs AVPlayer's wall-clock date of the frame on screen.
    var avPlayer: AVPlayer { player }
}

final class AVLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
