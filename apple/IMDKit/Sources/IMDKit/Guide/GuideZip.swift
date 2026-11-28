import Foundation

/// Minimal zip reader (central directory; stored and DEFLATE entries) for logo packs: tvOS has no zip API.
struct GuideZip {
    struct Entry { let name: String; let method: UInt16; let flags: UInt16; let compressedSize: Int; let size: Int; let localOffset: Int }
    struct Unreadable: Error {}

    let data: Data
    let entries: [Entry]

    init(_ data: Data) throws {
        self.data = data
        let bytes = [UInt8](data)
        func u16(_ i: Int) throws -> Int { guard i + 2 <= bytes.count else { throw Unreadable() }; return Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) throws -> Int { guard i + 4 <= bytes.count else { throw Unreadable() }; return try u16(i) | u16(i + 2) << 16 }
        // End of central directory: the last 0x06054b50 within the 64 KiB comment window.
        guard bytes.count >= 22 else { throw Unreadable() }
        var eocd = -1
        var i = bytes.count - 22
        let lowest = max(0, bytes.count - 22 - 65_535)
        while i >= lowest {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw Unreadable() }
        let count = try u16(eocd + 10)
        var p = try u32(eocd + 16)
        var out: [Entry] = []
        for _ in 0..<count {
            guard try u32(p) == 0x02014B50 else { throw Unreadable() }
            let flags = try u16(p + 8), method = try u16(p + 10)
            let csize = try u32(p + 20), size = try u32(p + 24)
            let nlen = try u16(p + 28), xlen = try u16(p + 30), clen = try u16(p + 32)
            let local = try u32(p + 42)
            guard p + 46 + nlen <= bytes.count else { throw Unreadable() }
            let raw = Data(bytes[(p + 46)..<(p + 46 + nlen)])
            // Bit 11 marks UTF-8 names; others are CP437, read as UTF-8 when valid, else Latin-1.
            guard let name = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) else { throw Unreadable() }
            out.append(Entry(name: name, method: UInt16(method), flags: UInt16(flags), compressedSize: csize, size: size, localOffset: local))
            p += 46 + nlen + xlen + clen
        }
        entries = out
    }

    func contents(_ e: Entry) throws -> Data {
        let b = data.startIndex
        func u16(_ i: Int) throws -> Int {
            guard i + 2 <= data.count else { throw Unreadable() }
            return Int(data[b + i]) | Int(data[b + i + 1]) << 8
        }
        guard e.flags & 1 == 0 else { throw Unreadable() } // encrypted
        guard e.localOffset + 30 <= data.count, try u16(e.localOffset) == 0x4B50, try u16(e.localOffset + 2) == 0x0403 else { throw Unreadable() }
        let start = e.localOffset + 30 + (try u16(e.localOffset + 26)) + (try u16(e.localOffset + 28))
        guard start + e.compressedSize <= data.count else { throw Unreadable() }
        let body = data.subdata(in: (b + start)..<(b + start + e.compressedSize))
        switch e.method {
        case 0: return body
        case 8:
            guard let out = try? GuideInflater.inflateAll(body, format: .raw, sizeHint: e.size), out.count == e.size else { throw Unreadable() }
            return out
        default: throw Unreadable()
        }
    }
}
