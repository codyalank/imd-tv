import UIKit
import AVFoundation
import Libmpv
import IMDKit

/// libmpv (MPVKit) for what AVPlayer can't open: raw MPEG-TS live streams, MKV/AVI films, DTS audio. Renders with
/// gpu-next over MoltenVK into a CAMetalLayer, decoding with VideoToolbox (MPVKit's tvOS demo setup).
@MainActor
final class MPVEngine: PlaybackEngine {
    private let mpvView = MPVView()
    var view: UIView { mpvView }
    nonisolated(unsafe) private var mpv: OpaquePointer?
    private weak var owner: MediaPlayer?
    nonisolated private let queue = DispatchQueue(label: "mpv-events", qos: .userInitiated)
    private var lastPos: Int64 = 0
    private var lastDur: Int64?
    private var started = false
    /// Live pause (#79): the bytes mpv keeps behind (and, paused, ahead of) the picture; 0 = none.
    private(set) var keepBytes: Int64 = 0
    private var cacheState: String?
    private var meter = FrameRateMeter()

    init(owner: MediaPlayer, keepBytes: Int64 = 0) {
        self.owner = owner
        self.keepBytes = keepBytes
        guard let h = mpv_create() else { NSLog("HouseTV: mpv_create failed"); return }
        mpv = h
        var layer = mpvView.metal
        check(mpv_set_option(h, "wid", MPV_FORMAT_INT64, &layer))
        set("vo", "gpu-next"); set("gpu-api", "vulkan"); set("gpu-context", "moltenvk")
        set("hwdec", "videotoolbox"); set("video-rotate", "no")
        set("keep-open", "no"); set("idle", "yes")
        set("cache", "yes"); set("demuxer-max-bytes", "64MiB"); set("demuxer-readahead-secs", "20")
        set("network-timeout", "15")
        if keepBytes > 0 {
            // Live pause (#79). Android saves the stream to files itself (Timeshift.kt, HlsShift.kt); mpv's demuxer cache
            // already does that job for any live stream it plays, TS or HLS: it keeps reading while paused, and seeks inside
            // what it holds even on a stream that can't seek. An hour of HD is ~4 GB, far past Apple TV's RAM, so the
            // packets go to a file in tmp (cache-on-disk; mpv unlinks it at once, so nothing is left behind). The limit is
            // bytes, not minutes: MediaPlayer sizes it from the Live pause minutes and the stream's measured rate.
            set("demuxer-max-bytes", "\(keepBytes)"); set("demuxer-max-back-bytes", "\(keepBytes)")
            set("demuxer-seekable-cache", "yes"); set("force-seekable", "yes")
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("timeshift", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            set("cache-on-disk", "yes"); set("demuxer-cache-dir", dir.path)
        }
        set("subs-fallback", "yes")
        set("audio-channels", "auto-safe")
        set("input-default-bindings", "no"); set("input-vo-keyboard", "no")
        check(mpv_request_log_messages(h, "warn"))
        check(mpv_initialize(h))
        mpv_observe_property(h, 1, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(h, 2, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(h, 3, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(h, 4, "video-params/h", MPV_FORMAT_INT64)
        mpv_observe_property(h, 5, "container-fps", MPV_FORMAT_DOUBLE)
        mpv_observe_property(h, 6, "audio-params/channel-count", MPV_FORMAT_INT64)
        mpv_observe_property(h, 7, "core-idle", MPV_FORMAT_FLAG)
        mpv_observe_property(h, 8, "video-params/w", MPV_FORMAT_INT64)
        // As a JSON string: read off the event thread, so the UI never waits on mpv's core for it.
        if keepBytes > 0 { mpv_observe_property(h, 9, "demuxer-cache-state", MPV_FORMAT_STRING) }
        mpv_set_wakeup_callback(h, { ctx in
            let me = Unmanaged<MPVEngine>.fromOpaque(ctx!).takeUnretainedValue()
            me.queue.async { me.drain() }
        }, Unmanaged.passRetained(self).toOpaque())
    }

    private func set(_ k: String, _ v: String) {
        guard let mpv else { return }
        let rc = mpv_set_option_string(mpv, k, v)
        if rc < 0 { NSLog("HouseTV: mpv option %@=%@: %@", k, v, String(cString: mpv_error_string(rc))) }
    }
    private func check(_ rc: Int32) { if rc < 0 { NSLog("HouseTV: mpv: %@", String(cString: mpv_error_string(rc))) } }

    private func command(_ args: [String]) {
        guard let mpv else { return }
        var cargs: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) } + [nil]
        defer { for p in cargs where p != nil { free(UnsafeMutablePointer(mutating: p!)) } }
        check(mpv_command(mpv, &cargs))
    }

    func load(_ req: StreamRequest, startMs: Int64) {
        var opts: [String] = []
        if let ua = req.headers["User-Agent"] { opts.append("user-agent=\"\(ua.replacingOccurrences(of: "\"", with: ""))\"") }
        let other = req.headers.filter { $0.key != "User-Agent" }.map { "\($0.key): \($0.value)" }
        if !other.isEmpty { opts.append("http-header-fields=\"\(other.joined(separator: ",").replacingOccurrences(of: "\"", with: ""))\"") }
        if startMs > 0 { opts.append("start=\(Double(startMs) / 1000)") }
        meter.reset()
        command(["loadfile", req.url, "replace", "-1", opts.joined(separator: ",")])
    }

    nonisolated private func drain() {
        while true {
            let (id, payload) = self.next()
            if id == MPV_EVENT_NONE { break }
            if let payload { DispatchQueue.main.async { MainActor.assumeIsolated { self.apply(payload) } } }
            if id == MPV_EVENT_SHUTDOWN { break }
        }
    }

    private enum EventPayload: @unchecked Sendable { case prop(String, Double?), text(String, String?), endFile(Int32, Int32), fileLoaded, log(String) }

    nonisolated private func next() -> (mpv_event_id, EventPayload?) {
        guard let mpv, let ev = mpv_wait_event(mpv, 0) else { return (MPV_EVENT_NONE, nil) }
        let e = ev.pointee
        switch e.event_id {
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let p = e.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { return (e.event_id, nil) }
            let name = String(cString: p.name)
            if p.format == MPV_FORMAT_STRING {
                let str = p.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee.map { String(cString: $0) }
                return (e.event_id, .text(name, str))
            }
            var v: Double?
            switch p.format {
            case MPV_FORMAT_DOUBLE: v = p.data?.assumingMemoryBound(to: Double.self).pointee
            case MPV_FORMAT_INT64: v = p.data.map { Double($0.assumingMemoryBound(to: Int64.self).pointee) }
            case MPV_FORMAT_FLAG: v = p.data.map { Double($0.assumingMemoryBound(to: Int32.self).pointee) }
            default: v = nil
            }
            return (e.event_id, .prop(name, v))
        case MPV_EVENT_END_FILE:
            let ef = e.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee
            return (e.event_id, .endFile(Int32(ef?.reason.rawValue ?? 0), ef?.error ?? 0))
        case MPV_EVENT_FILE_LOADED:
            return (e.event_id, .fileLoaded)
        case MPV_EVENT_LOG_MESSAGE:
            if let m = e.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee {
                return (e.event_id, .log("[\(String(cString: m.prefix))] \(String(cString: m.text))"))
            }
            return (e.event_id, nil)
        default:
            return (e.event_id, nil)
        }
    }

    private var fmt = StreamFormats()

    private func apply(_ p: EventPayload) {
        guard let owner else { return }
        switch p {
        case .prop(let name, let v):
            switch name {
            case "paused-for-cache": owner.engineBuffering(self, (v ?? 0) != 0)
            case "core-idle": if started { owner.engineBuffering(self, (v ?? 0) != 0) }
            case "time-pos":
                if let v {
                    lastPos = Int64(v * 1000)
                    // Match frame rate (#100): live .ts rarely states its rate; the first frames' stamps give it (2a28249).
                    // time-pos moves once a frame; a stamp seen late only makes a long gap, which frameRateFrom leaves out.
                    if started, meter.fps == nil, let fps = meter.add(Int64(v * 1_000_000)) {
                        fmt.measuredFrameRate = fps; owner.engineFormats(self, fmt)
                        NSLog("HouseTV: mpv measured %.3f fps (stream says %@)", fps, fmt.frameRate.map { String(format: "%.3f", $0) } ?? "nothing")
                    }
                }
            case "duration": lastDur = v.map { Int64($0 * 1000) }
            case "video-params/h":
                fmt.height = v.map(Int.init); owner.engineFormats(self, fmt)
                if let v { NSLog("HouseTV: mpv video %dp", Int(v)) }
            case "container-fps": fmt.frameRate = v; owner.engineFormats(self, fmt)
            case "audio-params/channel-count": fmt.audioChannels = v.map(Int.init); owner.engineFormats(self, fmt)
            case "video-params/w": videoWidth = v.map(Int.init)
            default: break
            }
        case .text(let name, let v):
            if name == "demuxer-cache-state" { cacheState = v }
        case .fileLoaded:
            started = true
            meter.reset()
            NSLog("HouseTV: mpv file loaded")
            logTracks()
        case .endFile(let reason, let err):
            // MPV_END_FILE_REASON_ERROR = 4
            if reason == 4 { owner.engineFailed(self, String(cString: mpv_error_string(err))) }
            else if reason == 0, lastDur == nil { owner.engineFailed(self, "The stream ended") } // live stream dropped
            else if reason == 0 { owner.engineEnded(self) } // a film or episode played to its end (#71)
        case .log(let s):
            NSLog("HouseTV mpv %@", s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func stop() {
        guard let h = mpv else { return }
        mpv = nil
        mpv_set_wakeup_callback(h, nil, nil)
        let me = Unmanaged.passUnretained(self)
        queue.async {
            mpv_terminate_destroy(h)
            me.release() // the wakeup callback's reference
        }
    }

    func setPaused(_ p: Bool) {
        guard let mpv else { return }
        var flag: Int32 = p ? 1 : 0
        check(mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag))
    }
    func seek(toMs: Int64) { command(["seek", String(Double(toMs) / 1000), "absolute+exact"]) }
    var positionMs: Int64 { lastPos }
    var durationMs: Int64? { lastDur }

    // MARK: live pause (#79)

    /// What mpv holds of the channel, from its last cache report; nil without live pause or before there's any.
    func shiftWindow() -> LivePause.Window? {
        guard keepBytes > 0, let cacheState else { return nil }
        return LivePause.window(cacheState: cacheState, posMs: lastPos)
    }

    /// Scanning: a nearby keyframe is enough, and much quicker than an exact frame.
    func seekFast(toMs: Int64) { command(["seek", String(Double(toMs) / 1000), "absolute+keyframes"]) }

    func setSpeed(_ x: Double) {
        guard let mpv else { return }
        var v = x
        check(mpv_set_property(mpv, "speed", MPV_FORMAT_DOUBLE, &v))
    }

    /// A new limit once the stream's rate is known (the demuxer reads its options again when they change).
    func setKeep(_ bytes: Int64) {
        guard keepBytes > 0, bytes > 0, let mpv else { return }
        keepBytes = bytes
        for k in ["demuxer-max-bytes", "demuxer-max-back-bytes"] { check(mpv_set_property_string(mpv, k, "\(bytes)")) }
    }

    // MARK: match frame rate (#100)

    private var videoWidth: Int?

    /// The TV mode for this stream: its rate and size. mpv draws SDR into its Metal layer, so no HDR is asked for.
    func displayCriteria(fps: Double?) async -> AVDisplayCriteria? {
        guard let fps, fps >= 10, let w = videoWidth, let h = fmt.height, w > 0, h > 0, let mpv else { return nil }
        let codec = mpv_get_property_string(mpv, "video-format").map { p in defer { mpv_free(p) }; return String(cString: p) } ?? ""
        let type: CMVideoCodecType = switch codec {
        case "hevc": kCMVideoCodecType_HEVC
        case "mpeg2video": kCMVideoCodecType_MPEG2Video
        case "vp9": kCMVideoCodecType_VP9
        case "av1": kCMVideoCodecType_AV1
        default: kCMVideoCodecType_H264
        }
        var fd: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: type, width: Int32(w), height: Int32(h), extensions: nil,
                                             formatDescriptionOut: &fd) == noErr, let fd else { return nil }
        return AVDisplayCriteria(refreshRate: Float(fps), formatDescription: fd)
    }

    /// The player log lists every audio/video track with its codec, and the decoder in use (db20f05): shows why a stream
    /// starts audio-only.
    private func logTracks() {
        guard let mpv, let p = mpv_get_property_string(mpv, "track-list") else { return }
        let json = String(cString: p); mpv_free(p)
        guard let list = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return }
        let tracks = list.map { t -> String in
            let type = t["type"] as? String ?? "?"
            let codec = t["codec"] as? String ?? "?"
            let lang = (t["lang"] as? String).map { "/" + $0 } ?? ""
            return "\(type)/\(codec)\(lang)\((t["selected"] as? Bool) == true ? "*" : "")"
        }
        let hw = mpv_get_property_string(mpv, "hwdec-current").map { p in defer { mpv_free(p) }; return String(cString: p) } ?? "none"
        NSLog("HouseTV: mpv tracks %@ (hwdec %@)", tracks.joined(separator: ", "), hw)
    }
}

/// MoltenVK sets drawableSize to 1x1 to force a presentation; ignore that (MPVKit demo workaround).
final class MetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue } }
    }
}

final class MPVView: UIView {
    let metal = MetalLayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        metal.contentsScale = UIScreen.main.nativeScale
        metal.framebufferOnly = true
        metal.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(metal)
        backgroundColor = .black
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); metal.frame = bounds }
}
