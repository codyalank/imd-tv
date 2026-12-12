import Foundation

// The tvOS Top Shelf, Apple TV's counterpart of the Android TV home screen cards (#67, home/WatchNext.kt): the last live
// channel and the movies and series of Continue watching. The app leaves a small snapshot in the App Group's defaults
// when it goes to the background (the only time the Top Shelf shows); the extension reads it. Cards open the app by
// `housetv://` links, as Android's HOME_CARD intents.

/// The App Group the app and its Top Shelf extension share.
public let TOP_SHELF_GROUP = "group.net.codylab.housetv"
/// The snapshot's key in the group's defaults (JSON of `TopShelfSnapshot`).
public let TOP_SHELF_KEY = "topShelf.v1"
public let HOUSETV_SCHEME = "housetv"
/// At most this many movies and series (WatchNext.MAX_VOD).
public let TOP_SHELF_MAX_VOD = 10

/// What a card opens.
public enum TopShelfTarget: Equatable, Sendable {
    /// The last channel, full screen (whatever Last channel on start says).
    case live
    /// A movie's or series' page.
    case title(provider: String, kind: Kind, remoteId: String)

    private static let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    private static func seg(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: plain) ?? s }

    /// housetv://live, housetv://title/<provider>/<movie|series>/<remoteId> (segments percent-encoded).
    public var url: URL {
        switch self {
        case .live: return URL(string: "\(HOUSETV_SCHEME)://live")!
        case let .title(p, k, id): return URL(string: "\(HOUSETV_SCHEME)://title/\(Self.seg(p))/\(k.rawValue)/\(Self.seg(id))")!
        }
    }

    public init?(url: URL) {
        guard url.scheme == HOUSETV_SCHEME, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        switch c.host {
        case "live": self = .live
        case "title":
            let parts = c.percentEncodedPath.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
            guard parts.count == 3, let k = Kind(rawValue: parts[1]), k != .live, !parts[0].isEmpty, !parts[2].isEmpty else { return nil }
            self = .title(provider: parts[0], kind: k, remoteId: parts[2])
        default: return nil
        }
    }
}

public struct TopShelfCard: Codable, Equatable, Sendable {
    public var title: String
    /// http(s) or a file in the group container; nil = none the Top Shelf can load.
    public var image: String?
    /// A channel logo (square card); else a poster.
    public var square: Bool
    public var positionMs: Int64
    public var durationMs: Int64
    public var link: String
    public init(title: String, image: String?, square: Bool = false, positionMs: Int64 = 0, durationMs: Int64 = 0, link: String) {
        self.title = title; self.image = image; self.square = square; self.positionMs = positionMs; self.durationMs = durationMs; self.link = link
    }
}

/// The two Top Shelf rows, titles already in the app's language (the extension has no string tables).
public struct TopShelfSnapshot: Codable, Equatable, Sendable {
    public var liveTitle: String
    public var live: [TopShelfCard]
    public var vodTitle: String
    public var vod: [TopShelfCard]
    public init(liveTitle: String = "", live: [TopShelfCard] = [], vodTitle: String = "", vod: [TopShelfCard] = []) {
        self.liveTitle = liveTitle; self.live = live; self.vodTitle = vodTitle; self.vod = vod
    }
    public var isEmpty: Bool { live.isEmpty && vod.isEmpty }
}

/// One saved watch position (a movie, or an episode of series `remoteId`), with what the card shows.
public struct TopShelfProgress: Equatable, Sendable {
    public var provider: String, kind: Kind, remoteId: String
    public var positionMs: Int64, durationMs: Int64, at: Int64, completed: Bool
    public var title: String, poster: String?
    public init(provider: String, kind: Kind, remoteId: String, positionMs: Int64, durationMs: Int64, at: Int64, completed: Bool, title: String, poster: String?) {
        self.provider = provider; self.kind = kind; self.remoteId = remoteId; self.positionMs = positionMs; self.durationMs = durationMs
        self.at = at; self.completed = completed; self.title = title; self.poster = poster
    }
}

/// A picture the Top Shelf can load itself: a web address with no login placeholder left. `login` puts the playlist's
/// login back (Plex posters carry X-Plex-Token, Jellyfin/Emby api_key): Cody chose Plex posters on the Top Shelf over
/// keeping the token out of the App Group defaults (only this app and its Top Shelf can read them).
public func topShelfImage(_ url: String?, login: Login? = nil) -> String? {
    guard var u = url, u.hasPrefix("http://") || u.hasPrefix("https://") else { return nil }
    if let login { u = withLogin(u, login) }
    // The placeholders as saved or percent-encoded (Plex image links carry "%7Eiptvp%7E").
    guard !u.contains("iptvp"), !u.contains("iptvu") else { return nil }
    return u
}

/// As Continue watching (WatchNext.cards): newest first, one card per title, movies left part-way and series with an
/// episode in progress or watched in the last 30 days; at most `max`. Movies carry their position for the progress bar.
public func topShelfVodCards(_ rows: [TopShelfProgress], now: Int64, max: Int = TOP_SHELF_MAX_VOD,
                             login: (String) -> Login? = { _ in nil }) -> [TopShelfCard] {
    let recent = now - 30 * 24 * 3_600_000
    var seen = Set<String>()
    return rows.sorted { $0.at > $1.at }
        .filter { seen.insert("\($0.provider)\u{1}\($0.kind.rawValue)\u{1}\($0.remoteId)").inserted }
        .filter { ($0.kind == .movie && !$0.completed) || ($0.kind == .series && (!$0.completed || $0.at > recent)) }
        .prefix(max)
        .map { r in
            TopShelfCard(title: r.title, image: topShelfImage(r.poster, login: login(r.provider)), positionMs: r.kind == .movie ? r.positionMs : 0,
                         durationMs: r.kind == .movie ? r.durationMs : 0,
                         link: TopShelfTarget.title(provider: r.provider, kind: r.kind, remoteId: r.remoteId).url.absoluteString)
        }
}
