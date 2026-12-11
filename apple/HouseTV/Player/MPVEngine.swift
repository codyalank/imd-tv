import UIKit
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

    init(owner: MediaPlayer) {
        self.owner = owner
        guard let h = mpv_create() else { NSLog("HouseTV: mpv_create failed"); return }
        mpv = h
        var layer = mpvView.metal
        check(mpv_set_option(h, "wid", MPV_FORMAT_INT64, &layer))
        set("vo", "gpu-next"); set("gpu-api", "vulkan"); set("gpu-context", "moltenvk")
        set("hwdec", "videotoolbox"); set("video-rotate", "no")
        set("keep-open", "no"); set("idle", "yes")
        set("cache", "yes"); set("demuxer-max-bytes", "64MiB"); set("demuxer-readahead-secs", "20")
        set("network-timeout", "15")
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

    private enum EventPayload: @unchecked Sendable { case prop(String, Double?), endFile(Int32, Int32), fileLoaded, log(String) }

    nonisolated private func next() -> (mpv_event_id, EventPayload?) {
        guard let mpv, let ev = mpv_wait_event(mpv, 0) else { return (MPV_EVENT_NONE, nil) }
        let e = ev.pointee
        switch e.event_id {
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let p = e.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { return (e.event_id, nil) }
            let name = String(cString: p.name)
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
            case "time-pos": if let v { lastPos = Int64(v * 1000) }
            case "duration": lastDur = v.map { Int64($0 * 1000) }
            case "video-params/h":
                fmt.height = v.map(Int.init); owner.engineFormats(self, fmt)
                if let v { NSLog("HouseTV: mpv video %dp", Int(v)) }
            case "container-fps": fmt.frameRate = v; owner.engineFormats(self, fmt)
            case "audio-params/channel-count": fmt.audioChannels = v.map(Int.init); owner.engineFormats(self, fmt)
            default: break
            }
        case .fileLoaded:
            started = true
            NSLog("HouseTV: mpv file loaded")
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
