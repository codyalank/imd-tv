import Foundation
import zlib

public struct GuideInflateError: Error, Equatable, LocalizedError {
    public var message: String
    public var errorDescription: String? { message }
}

/// Streaming zlib inflater: gzip (`.gzip`, every member of a multi-member file, CRC checked by zlib) or the raw DEFLATE
/// of zip entries (`.raw`). Port of the GZIPInputStream use in EpgImporter.
final class GuideInflater {
    enum Format { case gzip, raw }
    private var strm = z_stream()
    private let format: Format
    private var ended = false
    private var done = false
    private var out = [UInt8](repeating: 0, count: 256 * 1024)

    init(_ format: Format) throws {
        self.format = format
        let bits: Int32 = format == .gzip ? 15 + 16 : -15
        guard inflateInit2_(&strm, bits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw GuideInflateError(message: "zlib init failed")
        }
    }

    deinit { inflateEnd(&strm) }

    /// Inflates `input`, handing each decompressed chunk to `emit`.
    func feed(_ input: Data, _ emit: (Data) throws -> Void) throws {
        if done || input.isEmpty { return }
        var bytes = [UInt8](input)
        var start = 0
        if ended {
            // Another gzip member, or trailing junk (ignored, as GZIPInputStream does).
            guard format == .gzip, bytes.count >= 2, bytes[0] == 0x1F, bytes[1] == 0x8B else { done = true; return }
            inflateReset(&strm); ended = false
        }
        let count = bytes.count
        try bytes.withUnsafeMutableBufferPointer { inBuf in
            strm.next_in = inBuf.baseAddress
            strm.avail_in = uInt(count)
            while true {
                let produced: Int
                var rc: Int32 = Z_OK
                produced = out.withUnsafeMutableBufferPointer { ob -> Int in
                    strm.next_out = ob.baseAddress
                    strm.avail_out = uInt(ob.count)
                    rc = zlib.inflate(&strm, Z_NO_FLUSH)
                    return ob.count - Int(strm.avail_out)
                }
                if produced > 0 { try emit(Data(out[0..<produced])) }
                if rc == Z_STREAM_END {
                    ended = true
                    let left = Int(strm.avail_in)
                    if left == 0 { return }
                    start = count - left
                    guard format == .gzip, left >= 2, inBuf[start] == 0x1F, inBuf[start + 1] == 0x8B else { done = true; return }
                    inflateReset(&strm); ended = false
                    strm.next_in = inBuf.baseAddress! + start
                    strm.avail_in = uInt(left)
                    continue
                }
                if rc == Z_BUF_ERROR { return } // needs more input
                guard rc == Z_OK else {
                    throw GuideInflateError(message: strm.msg.map { String(cString: $0) } ?? "Corrupt compressed data (\(rc))")
                }
                if strm.avail_in == 0 && strm.avail_out != 0 { return }
            }
        }
    }

    /// Throws when the stream stopped part-way (a truncated download).
    func finish() throws {
        if !ended && !done { throw GuideInflateError(message: "Unexpected end of compressed stream") }
    }

    /// One whole buffer (zip entries).
    static func inflateAll(_ data: Data, format: Format, sizeHint: Int = 0) throws -> Data {
        let z = try GuideInflater(format)
        var out = Data(capacity: sizeHint)
        try z.feed(data) { out.append($0) }
        try z.finish()
        return out
    }
}

/// Test and pack helper: zlib-compresses `data` as gzip or raw DEFLATE.
func guideDeflate(_ data: Data, format: GuideInflater.Format) -> Data {
    var strm = z_stream()
    let bits: Int32 = format == .gzip ? 15 + 16 : -15
    deflateInit2_(&strm, Z_DEFAULT_COMPRESSION, Z_DEFLATED, bits, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    defer { deflateEnd(&strm) }
    var input = [UInt8](data)
    var result = Data()
    var buf = [UInt8](repeating: 0, count: 64 * 1024)
    let n = input.count
    input.withUnsafeMutableBufferPointer { ib in
        strm.next_in = ib.baseAddress
        strm.avail_in = uInt(n)
        var rc: Int32 = Z_OK
        repeat {
            let produced = buf.withUnsafeMutableBufferPointer { ob -> Int in
                strm.next_out = ob.baseAddress
                strm.avail_out = uInt(ob.count)
                rc = deflate(&strm, Z_FINISH)
                return ob.count - Int(strm.avail_out)
            }
            result.append(contentsOf: buf[0..<produced])
        } while rc == Z_OK
    }
    return result
}

/// CRC-32 (zip entries).
func guideCRC32(_ data: Data) -> UInt32 {
    data.withUnsafeBytes { raw -> UInt32 in
        UInt32(crc32(0, raw.bindMemory(to: Bytef.self).baseAddress, uInt(raw.count)))
    }
}
