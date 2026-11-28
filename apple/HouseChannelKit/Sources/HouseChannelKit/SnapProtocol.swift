import Foundation

/// Snapcast binary stream protocol (v2), the subset a player needs. Mirrors webos/app/snapcast.js.
///
/// Every message: 26-byte little-endian base header
///   u16 type, u16 id, u16 refersTo, i32 sent.sec, i32 sent.usec, i32 recv.sec, i32 recv.usec, u32 size
/// followed by `size` bytes of payload.
public enum Snap {
    public static let headerSize = 26

    public enum MsgType: UInt16 {
        case codecHeader = 1, wireChunk = 2, serverSettings = 3, time = 4, hello = 5
    }

    public struct Header: Equatable {
        public let type: UInt16
        public let id: UInt16
        public let refersTo: UInt16
        public let sentMs: Double
        public let receivedMs: Double
        public let size: UInt32
    }

    public struct PCMFormat: Equatable {
        public let rate: Int
        public let bits: Int
        public let channels: Int
    }

    public struct Settings: Equatable {
        public let bufferMs: Double
        public let latencyMs: Double
        public let volume: Double     // 0…100
        public let muted: Bool
        public init(bufferMs: Double, latencyMs: Double, volume: Double, muted: Bool) {
            self.bufferMs = bufferMs; self.latencyMs = latencyMs; self.volume = volume; self.muted = muted
        }
    }

    public enum Message: Equatable {
        /// `format` is set only for 16-bit PCM, the one codec this client plays.
        case codecHeader(codec: String, format: PCMFormat?)
        case wireChunk(timestampMs: Double, data: Data)
        case serverSettings(Settings)
        case time(latencyMs: Double)
        case other(UInt16)
    }

    // MARK: time values

    public static func tvToMs(_ sec: Int32, _ usec: Int32) -> Double { Double(sec) * 1000 + Double(usec) / 1000 }

    public static func msToTv(_ ms: Double) -> (Int32, Int32) {
        let sec = (ms / 1000).rounded(.down)
        return (Int32(sec), Int32(((ms - sec * 1000) * 1000).rounded()))
    }

    // MARK: encode

    public static func encode(type: MsgType, id: UInt16, sentMs: Double, payload: Data = Data()) -> Data {
        var d = Data(capacity: headerSize + payload.count)
        let tv = msToTv(sentMs)
        d.appendLE(type.rawValue); d.appendLE(id); d.appendLE(UInt16(0))
        d.appendLE(tv.0); d.appendLE(tv.1); d.appendLE(Int32(0)); d.appendLE(Int32(0))
        d.appendLE(UInt32(payload.count))
        d.append(payload)
        return d
    }

    /// u32 length + UTF-8 JSON, as Hello/ServerSettings carry it.
    public static func jsonPayload(_ o: [String: Any]) -> Data {
        let json = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
        var d = Data()
        d.appendLE(UInt32(json.count))
        d.append(json)
        return d
    }

    /// `id` = the House Channel room id, so the relay maps rooms to Snapcast clients.
    public static func hello(id: String, name: String, hostName: String) -> Data {
        jsonPayload(["Arch": "arm64", "ClientName": name, "HostName": hostName, "ID": id, "Instance": 1,
                     "MAC": "00:00:00:00:00:00", "OS": "tvOS", "SnapStreamProtocolVersion": 2,
                     "Version": "0.31.0"])
    }

    public static func timeRequest(id: UInt16, nowMs: Double) -> Data {
        encode(type: .time, id: id, sentMs: nowMs, payload: Data(count: 8))
    }

    // MARK: decode

    public static func parseHeader(_ d: Data) -> Header? {
        guard d.count >= headerSize else { return nil }
        return Header(type: d.le(0), id: d.le(2), refersTo: d.le(4),
                      sentMs: tvToMs(d.le(6), d.le(10)), receivedMs: tvToMs(d.le(14), d.le(18)),
                      size: d.le(22))
    }

    public static func parseBody(_ h: Header, _ body: Data) throws -> Message {
        let b = Data(body)   // rebase indices to 0
        func need(_ n: Int) throws { if b.count < n { throw ProtocolError("snapcast: short message type \(h.type)") } }
        switch MsgType(rawValue: h.type) {
        case .serverSettings:
            try need(4)
            let n = Int(b.le(0) as UInt32); try need(4 + n)
            guard let o = try? JSONSerialization.jsonObject(with: b.subdata(in: 4..<4 + n)) as? [String: Any] else {
                throw ProtocolError("snapcast: bad server settings")
            }
            return .serverSettings(Settings(
                bufferMs: RelayProtocol.num(o["bufferMs"]) ?? 1000,
                latencyMs: RelayProtocol.num(o["latency"]) ?? 0,
                volume: RelayProtocol.num(o["volume"]) ?? 100,
                muted: o["muted"] as? Bool ?? false))
        case .codecHeader:
            try need(4)
            let cn = Int(b.le(0) as UInt32); try need(8 + cn)
            let codec = String(decoding: b.subdata(in: 4..<4 + cn), as: UTF8.self)
            let hn = Int(b.le(4 + cn) as UInt32); try need(8 + cn + hn)
            let header = b.subdata(in: 8 + cn..<8 + cn + hn)
            var fmt: PCMFormat?
            if codec == "pcm", header.count >= 36 {
                let f = PCMFormat(rate: Int(header.le(24) as UInt32), bits: Int(header.le(34) as UInt16),
                                  channels: Int(header.le(22) as UInt16))
                if f.bits == 16, f.channels > 0, f.rate > 0 { fmt = f }
            }
            return .codecHeader(codec: codec, format: fmt)
        case .wireChunk:
            try need(12)
            let ts = tvToMs(b.le(0), b.le(4))
            let n = Int(b.le(8) as UInt32); try need(12 + n)
            return .wireChunk(timestampMs: ts, data: b.subdata(in: 12..<12 + n))
        case .time:
            try need(8)
            return .time(latencyMs: tvToMs(b.le(0), b.le(4)))
        default:
            return .other(h.type)
        }
    }

    // MARK: clock

    /// Time reply → (diff, rtt): serverClock = clientClock + diff.
    /// c2s = server received − client sent (the reply's latency); s2c = client received − server sent.
    public static func timeSample(replySentMs: Double, replyLatencyMs: Double, nowMs: Double) -> (diff: Double, rtt: Double) {
        let c2s = replyLatencyMs
        let s2c = nowMs - replySentMs
        return ((c2s - s2c) / 2, c2s + s2c)
    }

    /// Robust clock offset: median diff of the lowest-RTT third of recent samples.
    public struct TimeFilter {
        public let size: Int
        private var samples: [(diff: Double, rtt: Double)] = []
        public init(size: Int = 60) { self.size = size }
        public var count: Int { samples.count }
        public mutating func add(diff: Double, rtt: Double) {
            samples.append((diff, rtt))
            if samples.count > size { samples.removeFirst() }
        }
        public mutating func clear() { samples.removeAll() }
        public var diff: Double? {
            guard !samples.isEmpty else { return nil }
            let best = samples.sorted { $0.rtt < $1.rtt }
                .prefix(max(1, Int((Double(samples.count) / 3).rounded(.up))))
                .map(\.diff).sorted()
            return best[best.count / 2]
        }
    }

    // MARK: scheduling

    public enum Placement: Equatable {
        /// Append right after the previous chunk; `adjustFrames` > 0 = pad that many frames
        /// (play later), < 0 = drop that many from the chunk start (play earlier).
        case contiguous(adjustFrames: Int)
        /// Too far off (or first chunk): start this chunk exactly at its ideal frame.
        case resync
    }

    /// Where a chunk goes relative to the running schedule (frames in the player timeline).
    ///  |err| < 2 ms: contiguous; < 50 ms: contiguous, nudged by ≤ maxNudge frames per chunk
    ///  (≈0.2% on 20 ms chunks, inaudible); beyond: resync.
    public static func place(idealFrame: Double, nextFrame: Double?, sampleRate: Double,
                             maxNudge: Int = 2) -> Placement {
        guard let next = nextFrame else { return .resync }
        let err = idealFrame - next
        let errMs = err / sampleRate * 1000
        if abs(errMs) < 2 { return .contiguous(adjustFrames: 0) }
        if abs(errMs) < 50 {
            let n = min(maxNudge, Int(abs(err).rounded()))
            return .contiguous(adjustFrames: err > 0 ? n : -n)
        }
        return .resync
    }
}

// MARK: - little-endian helpers

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ v: T) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func le<T: FixedWidthInteger>(_ offset: Int) -> T {
        var v: T = 0
        let start = startIndex + offset
        _ = Swift.withUnsafeMutableBytes(of: &v) { copyBytes(to: $0, from: start..<start + MemoryLayout<T>.size) }
        return T(littleEndian: v)
    }
}
