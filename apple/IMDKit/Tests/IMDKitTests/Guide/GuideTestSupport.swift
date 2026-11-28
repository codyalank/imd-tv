import Foundation
import XCTest
@testable import IMDKit

/// Shared helpers for the Guide tests (stand-ins for Room's inMemoryDb, MockWebServer and java.util.zip).
enum GuideTest {
    static func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("guide-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func store() -> GuideStore { try! GuideStore(path: tempDir().appendingPathComponent("guide.sqlite").path) }

    static func channel(_ remoteId: String, _ name: String, tvgId: String? = nil, logo: String? = nil, number: Int? = nil) -> Channel {
        Channel(remoteId: remoteId, categoryRemoteId: nil, name: name, logo: logo, number: number, tvgId: tvgId, streamUrl: "http://h/\(remoteId)")
    }

    /// A zip with stored or deflated entries (nil data = a directory entry).
    static func zip(_ entries: [(String, Data?)], deflate: Bool = true) -> Data {
        var out = Data(), central = Data()
        func u16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: Int, _ d: inout Data) { u16(v & 0xFFFF, &d); u16((v >> 16) & 0xFFFF, &d) }
        for (name, data) in entries {
            let body = data ?? Data()
            let packed = deflate && !body.isEmpty ? guideDeflate(body, format: .raw) : body
            let method = deflate && !body.isEmpty ? 8 : 0
            let crc = Int(guideCRC32(body))
            let nameBytes = Data(name.utf8)
            let offset = out.count
            u32(0x04034B50, &out); u16(20, &out); u16(0x800, &out); u16(method, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(packed.count, &out); u32(body.count, &out); u16(nameBytes.count, &out); u16(0, &out)
            out.append(nameBytes); out.append(packed)
            u32(0x02014B50, &central); u16(20, &central); u16(20, &central); u16(0x800, &central); u16(method, &central)
            u16(0, &central); u16(0, &central); u32(crc, &central); u32(packed.count, &central); u32(body.count, &central)
            u16(nameBytes.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
            u32(0, &central); u32(offset, &central); central.append(nameBytes)
        }
        let cdOffset = out.count
        out.append(central)
        u32(0x06054B50, &out); u16(0, &out); u16(0, &out); u16(entries.count, &out); u16(entries.count, &out)
        u32(central.count, &out); u32(cdOffset, &out); u16(0, &out)
        return out
    }

    /// Deterministic pseudo-random bytes (kotlin.random.Random stand-in).
    static func bytes(_ seed: Int, _ n: Int = 64) -> Data {
        var x = UInt64(truncatingIfNeeded: seed &* 2654435761 &+ 1)
        return Data((0..<n).map { _ in x ^= x << 13; x ^= x >> 7; x ^= x << 17; return UInt8(truncatingIfNeeded: x) })
    }

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    static func xmltvTime(_ ms: Int64) -> String { stamp.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000)) + " +0000" }

    /// `<tv>` with channel "c" and `count` programmes of `stepMs` from `startMs`.
    static func generated(_ count: Int, _ startMs: Int64, stepMs: Int64 = 60_000) -> String {
        var s = "<tv><channel id=\"c\"><display-name>C</display-name></channel>"
        for i in 0..<count {
            let a = startMs + Int64(i) * stepMs
            s += "<programme start=\"\(xmltvTime(a))\" stop=\"\(xmltvTime(a + stepMs))\" channel=\"c\"><title>P\(i)</title></programme>"
        }
        return s + "</tv>"
    }
}
