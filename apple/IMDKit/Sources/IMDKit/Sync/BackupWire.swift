import Foundation

// Table-driven Codable for the backup / sync wire structs, so they read and write JSON the way the Android app's
// kotlinx.serialization does (Json { ignoreUnknownKeys = true; encodeDefaults = true }):
//  - every field is always written, nil as an explicit `null` (Kotlin fails on a missing field that has no default,
//    e.g. BPlaylist.userAgent, so Swift's usual "leave nil out" would break an Android reader);
//  - a field with a Kotlin default may be missing (older backups); a required one may not;
//  - unknown keys are ignored.

struct BackupWireKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

struct BackupWireField<Root> {
    let key: String
    let decode: (KeyedDecodingContainer<BackupWireKey>, inout Root) throws -> Void
    let encode: (inout KeyedEncodingContainer<BackupWireKey>, Root) throws -> Void

    /// `required`: the Kotlin field has no default, so a JSON without it is not a backup.
    init<T: Codable>(_ key: String, _ kp: WritableKeyPath<Root, T>, required: Bool = false) {
        self.key = key
        let k = BackupWireKey(key)
        decode = { c, root in
            if required { root[keyPath: kp] = try c.decode(T.self, forKey: k) }
            else if let v = try c.decodeIfPresent(T.self, forKey: k) { root[keyPath: kp] = v }
        }
        encode = { c, root in try c.encode(root[keyPath: kp], forKey: k) }
    }
}

protocol BackupWireCodable: Codable {
    static var wireFields: [BackupWireField<Self>] { get }
    /// The Kotlin defaults (required fields blank; decoding fills them or throws).
    init(wireDefaults: Void)
}

extension BackupWireCodable {
    init(wireFrom decoder: Decoder) throws {
        var s = Self(wireDefaults: ())
        let c = try decoder.container(keyedBy: BackupWireKey.self)
        for f in Self.wireFields { try f.decode(c, &s) }
        self = s
    }

    func wireEncode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: BackupWireKey.self)
        for f in Self.wireFields { try f.encode(&c, self) }
    }
}
