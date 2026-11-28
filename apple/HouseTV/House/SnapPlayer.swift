import AVFoundation
import Foundation
import HouseChannelKit
import Network

/// Native Snapcast client: plays the house music in sync with every other room while the
/// house is on music (the music HLS is a silent picture). Same protocol and timing rule as
/// webos/app/snapcast.js and the Android snapclient: a chunk stamped T (server clock) is heard at
/// T + bufferMs − latency, where latency is this room's Snapcast offset (set by calibration).
///
/// Speaks the binary protocol over TCP 1704. Only the "pcm" codec is played (the House stream
/// is configured codec=pcm). All state lives on `q`.
final class SnapPlayer {
    struct Target: Equatable { let host: String; let port: UInt16; let id: String; let name: String }

    private let q = DispatchQueue(label: "net.codylab.housechannel.snap", qos: .userInteractive)
    private var want: Target?
    private var conn: NWConnection?
    private var gen = 0
    private var timer: DispatchSourceTimer?
    private var msgId: UInt16 = 0

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var pcm: Snap.PCMFormat?
    private var format: AVAudioFormat?
    private var tf = Snap.TimeFilter()
    private var settings = Snap.Settings(bufferMs: 1000, latencyMs: 0, volume: 100, muted: false)
    private var nextFrame: Double?

    private var played = 0, late = 0, resyncs = 0
    private var state = "off"

    init() {
        engine.attach(node)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                               queue: nil) { [weak self] _ in
            self?.q.async { self?.engineChanged() }
        }
    }

    /// One line for the info panel.
    var summary: String {
        q.sync {
            guard want != nil else { return "off" }
            return "\(state) · played \(played) late \(late) resync \(resyncs)"
        }
    }

    func start(host: String, port: Int, id: String, name: String) {
        let t = Target(host: host, port: UInt16(clamping: port), id: id, name: name)
        q.async {
            if self.want == t, self.conn != nil { return }
            self.teardown()
            self.want = t
            houseLog.info("snapcast: joining \(host, privacy: .public):\(port) as \(id, privacy: .public)")
            self.connect()
        }
    }

    func stop() {
        q.async {
            guard self.want != nil else { return }
            houseLog.info("snapcast: leaving")
            self.want = nil
            self.teardown()
        }
    }

    // MARK: connection

    private func connect() {
        guard let w = want, let port = NWEndpoint.Port(rawValue: w.port) else { return }
        gen += 1
        let g = gen
        state = "connecting"
        let c = NWConnection(host: NWEndpoint.Host(w.host), port: port, using: .tcp)
        conn = c
        c.stateUpdateHandler = { [weak self] st in
            guard let self, g == self.gen else { return }
            switch st {
            case .ready: self.onReady(g)
            case .failed(let e): self.retry(g, "failed: \(e)")
            case .waiting(let e): self.retry(g, "waiting: \(e)")
            default: break
            }
        }
        c.start(queue: q)
    }

    private func retry(_ g: Int, _ why: String) {
        guard g == gen else { return }
        houseLog.warning("snapcast: \(why, privacy: .public); retrying in 3 s")
        closeConn()
        state = "retrying"
        gen += 1
        let g2 = gen
        q.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.gen == g2, self.want != nil else { return }
            self.connect()
        }
    }

    private func closeConn() {
        timer?.cancel(); timer = nil
        conn?.stateUpdateHandler = nil
        conn?.cancel(); conn = nil
        nextFrame = nil
        tf.clear()
    }

    private func teardown() {
        gen += 1
        closeConn()
        node.stop()
        engine.stop()
        pcm = nil; format = nil
        state = "off"
    }

    private func send(_ d: Data) {
        conn?.send(content: d, completion: .contentProcessed { err in
            if let err { houseLog.debug("snapcast send failed: \(err.localizedDescription, privacy: .public)") }
        })
    }

    private func onReady(_ g: Int) {
        guard let w = want else { return }
        state = "connected"
        msgId &+= 1
        send(Snap.encode(type: .hello, id: msgId, sentMs: monoMs(),
                         payload: Snap.hello(id: w.id, name: w.name, hostName: "appletv")))
        var n = 0
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self, g == self.gen else { return }
            n += 1
            if n <= 20 || n % 10 == 0 {               // fast first estimate, then 1/s
                self.msgId &+= 1
                self.send(Snap.timeRequest(id: self.msgId, nowMs: monoMs()))
            }
        }
        t.resume()
        timer = t
        readHeader(g)
    }

    private func readHeader(_ g: Int) {
        conn?.receive(minimumIncompleteLength: Snap.headerSize, maximumLength: Snap.headerSize) { [weak self] data, _, done, err in
            guard let self, g == self.gen else { return }
            guard err == nil, let data, data.count == Snap.headerSize, let h = Snap.parseHeader(data) else {
                return self.retry(g, err.map { "read: \($0)" } ?? (done ? "server closed" : "short header"))
            }
            guard h.size <= 4_000_000 else { return self.retry(g, "absurd message size \(h.size)") }
            if h.size == 0 { self.handle(h, Data()); return self.readHeader(g) }
            self.readBody(h, g)
        }
    }

    private func readBody(_ h: Snap.Header, _ g: Int) {
        let n = Int(h.size)
        conn?.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] data, _, done, err in
            guard let self, g == self.gen else { return }
            guard err == nil, let data, data.count == n else {
                return self.retry(g, err.map { "read: \($0)" } ?? (done ? "server closed" : "short body"))
            }
            self.handle(h, data)
            self.readHeader(g)
        }
    }

    // MARK: messages

    private func handle(_ h: Snap.Header, _ body: Data) {
        let m: Snap.Message
        do { m = try Snap.parseBody(h, body) } catch {
            houseLog.error("snapcast: \(String(describing: error), privacy: .public)")
            return
        }
        switch m {
        case .time(let latencyMs):
            let s = Snap.timeSample(replySentMs: h.sentMs, replyLatencyMs: latencyMs, nowMs: monoMs())
            tf.add(diff: s.diff, rtt: s.rtt)
        case .serverSettings(let s):
            settings = s
            node.volume = s.muted ? 0 : Float(s.volume / 100)
            houseLog.info("snapcast: buffer \(s.bufferMs) ms, latency \(s.latencyMs) ms, volume \(s.volume) muted \(s.muted)")
        case .codecHeader(let codec, let f):
            guard let f else {
                state = "unsupported codec \(codec)"
                houseLog.error("snapcast: codec \(codec, privacy: .public) unsupported; set codec=pcm (16 bit) on the House stream")
                pcm = nil
                return
            }
            configure(f)
        case .wireChunk(let ts, let data):
            play(ts, data)
        case .other:
            break
        }
    }

    private func configure(_ f: Snap.PCMFormat) {
        guard let af = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(f.rate),
                                     channels: AVAudioChannelCount(f.channels), interleaved: false) else { return }
        if format != af {
            node.stop()
            engine.stop()
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: af)
        }
        pcm = f; format = af
        startEngine()
        houseLog.info("snapcast: pcm \(f.rate) Hz \(f.bits) bit \(f.channels) ch")
    }

    private func startEngine() {
        do {
            if !engine.isRunning { try engine.start() }
            if !node.isPlaying { node.play() }
            state = "playing"
        } catch {
            state = "audio engine failed"
            houseLog.error("snapcast: engine start failed: \(error.localizedDescription, privacy: .public)")
        }
        nextFrame = nil
    }

    /// HDMI route/format change stops the engine; the node's timeline restarts.
    private func engineChanged() {
        houseLog.info("snapcast: audio configuration changed; restarting engine")
        nextFrame = nil
        if want != nil, format != nil { node.stop(); startEngine() }
    }

    private func play(_ tsMs: Double, _ data: Data) {
        guard let f = pcm, let af = format, let diff = tf.diff, engine.isRunning, node.isPlaying,
              let nt = node.lastRenderTime, nt.isHostTimeValid, nt.isSampleTimeValid,
              let pt = node.playerTime(forNodeTime: nt) else { return }
        let rate = af.sampleRate
        let session = AVAudioSession.sharedInstance()
        // server playout time → local clock → the moment it must leave the render cycle
        let heardS = (tsMs + settings.bufferMs - settings.latencyMs - diff) / 1000
        let renderS = heardS - session.outputLatency
        let nowFrame = Double(pt.sampleTime)
        let ideal = nowFrame + (renderS - AVAudioTime.seconds(forHostTime: nt.hostTime)) * rate

        let frames = data.count / (2 * f.channels)
        guard frames > 0 else { return }
        var adjust = 0
        let at: Double
        switch Snap.place(idealFrame: ideal, nextFrame: nextFrame, sampleRate: rate) {
        case .contiguous(let a): adjust = a; at = nextFrame!
        case .resync: at = ideal.rounded(); if nextFrame != nil { resyncs += 1 }
        }
        let headroom = (session.ioBufferDuration + 0.01) * rate
        if at < nowFrame + headroom {                       // too late to schedule: drop
            late += 1
            nextFrame = nil
            return
        }
        let skip = max(0, -adjust), pad = max(0, adjust)
        let outFrames = frames - skip + pad
        guard outFrames > 0, let buf = AVAudioPCMBuffer(pcmFormat: af, frameCapacity: AVAudioFrameCount(outFrames)),
              let ch = buf.floatChannelData else { return }
        buf.frameLength = AVAudioFrameCount(outFrames)
        data.withUnsafeBytes { raw in
            for c in 0..<f.channels {
                let out = ch[c]
                for i in 0..<outFrames {
                    let src = min(frames - 1, max(0, i - pad + skip))   // pad repeats frame 0
                    let s = raw.loadUnaligned(fromByteOffset: (src * f.channels + c) * 2, as: Int16.self)
                    out[i] = Float(Int16(littleEndian: s)) / 32768
                }
            }
        }
        node.scheduleBuffer(buf, at: AVAudioTime(sampleTime: AVAudioFramePosition(at), atRate: rate),
                            options: [], completionHandler: nil)
        nextFrame = at + Double(outFrames)
        played += 1
    }
}
