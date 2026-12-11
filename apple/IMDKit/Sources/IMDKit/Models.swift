import Foundation

/// Source-level models produced by a `PlaylistSource` (port of data/model/Models.kt).

public enum Kind: String, Codable, Sendable { case live, movie, series }

public enum StreamFormat: String, Codable, Sendable { case ts, hls }

public struct Category: Equatable, Hashable, Codable, Sendable {
    public var remoteId: String
    public var name: String
    public var kind: Kind
    public init(remoteId: String, name: String, kind: Kind) { self.remoteId = remoteId; self.name = name; self.kind = kind }
}

/// A channel's DRM as the playlist gave it (Kodi `license_type` / `license_key`).
public struct Drm: Equatable, Hashable, Codable, Sendable {
    public var type: String
    public var key: String?
    public init(type: String, key: String?) { self.type = type; self.key = key }
}

public struct Channel: Equatable, Hashable, Codable, Sendable, Identifiable {
    public var id: String { remoteId }
    public var remoteId: String
    public var categoryRemoteId: String?
    public var name: String
    public var logo: String?
    public var number: Int?
    public var tvgId: String?
    /// Saved link: login as `~iptvu~`/`~iptvp~` placeholders, optional `|Header=…` suffix.
    public var streamUrl: String
    public var drm: Drm?
    /// Days of past programmes the provider keeps (Xtream tv_archive_duration); nil = no catch-up.
    public var archiveDays: Int?
    /// M3U catch-up, packed "type|template".
    public var catchupSource: String?
    public init(remoteId: String, categoryRemoteId: String?, name: String, logo: String?, number: Int?, tvgId: String?,
                streamUrl: String, drm: Drm? = nil, archiveDays: Int? = nil, catchupSource: String? = nil) {
        self.remoteId = remoteId; self.categoryRemoteId = categoryRemoteId; self.name = name; self.logo = logo
        self.number = number; self.tvgId = tvgId; self.streamUrl = streamUrl; self.drm = drm
        self.archiveDays = archiveDays; self.catchupSource = catchupSource
    }
}

public struct Movie: Equatable, Hashable, Codable, Sendable {
    public var remoteId: String
    public var categoryRemoteId: String?
    public var name: String
    public var poster: String?
    public var year: Int?
    public var rating: Double?
    public var streamUrl: String?
    /// When the provider added it (epoch ms); nil = it doesn't say (M3U).
    public var added: Int64?
    public init(remoteId: String, categoryRemoteId: String?, name: String, poster: String?, year: Int?, rating: Double?,
                streamUrl: String?, added: Int64? = nil) {
        self.remoteId = remoteId; self.categoryRemoteId = categoryRemoteId; self.name = name; self.poster = poster
        self.year = year; self.rating = rating; self.streamUrl = streamUrl; self.added = added
    }
}

public struct Series: Equatable, Hashable, Codable, Sendable {
    public var remoteId: String
    public var categoryRemoteId: String?
    public var name: String
    public var poster: String?
    public var year: Int?
    public var rating: Double?
    public var added: Int64?
    public init(remoteId: String, categoryRemoteId: String?, name: String, poster: String?, year: Int?, rating: Double?, added: Int64? = nil) {
        self.remoteId = remoteId; self.categoryRemoteId = categoryRemoteId; self.name = name; self.poster = poster
        self.year = year; self.rating = rating; self.added = added
    }
}

public struct Episode: Equatable, Hashable, Codable, Sendable {
    public var remoteId: String
    public var season: Int
    public var number: Int
    public var title: String
    public var plot: String?
    public var thumb: String?
    public var durationSecs: Int?
    public var streamUrl: String
    public init(remoteId: String, season: Int, number: Int, title: String, plot: String?, thumb: String?, durationSecs: Int?, streamUrl: String) {
        self.remoteId = remoteId; self.season = season; self.number = number; self.title = title; self.plot = plot
        self.thumb = thumb; self.durationSecs = durationSecs; self.streamUrl = streamUrl
    }
}

public struct SeriesDetail: Equatable, Sendable {
    public var series: Series
    public var backdrop: String?
    public var plot: String?
    public var genre: String?
    public var episodes: [Episode]
}

public struct MovieDetail: Equatable, Sendable {
    public var movie: Movie
    public var backdrop: String?
    public var plot: String?
    public var genre: String?
    public var director: String?
    public var cast: String?
    public var durationSecs: Int?
    /// Picture height from the provider's info, when it gives one.
    public var height: Int?
}

/// A provider's catalogue (port of PlaylistSource.kt). Stream URLs are carried on the models.
public protocol PlaylistSource: Sendable {
    func liveCategories() async throws -> [Category]
    func liveChannels() async throws -> [Channel]
    func vodCategories() async throws -> [Category]
    func movies() async throws -> [Movie]
    func movieDetail(id: String) async throws -> MovieDetail
    func seriesCategories() async throws -> [Category]
    func series() async throws -> [Series]
    func seriesDetail(id: String) async throws -> SeriesDetail
    func epgUrls() -> [String]
    /// Malformed entries dropped while reading the source (call after the lists).
    func skipped() async throws -> Int

    /// Media servers: one library's (category's) titles, all of them or, with `since` (epoch ms), only those added or
    /// changed since then. `fetched` gets (titles so far, the library's total or nil). nil = not supported: sync uses movies().
    func moviesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Movie>?
    func seriesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Series>?
    /// Media servers: what the account is part-way through on the server itself, for Continue watching.
    func resumePoints() async throws -> [ResumePoint]
    /// Media servers: tell the server where this title was left. Others: nothing.
    func reportProgress(_ p: ProgressReport) async throws
    /// Media servers: subtitle files kept beside movie/episode `id`, for the player to side-load.
    func subtitles(id: String) async throws -> [SideSubtitle]
    /// Media servers (#71): where episode `id`'s intro is, in ms; nil = the server has none marked.
    func intro(id: String) async throws -> ClosedRange<Int64>?
}

public extension PlaylistSource {
    func skipped() async throws -> Int { 0 }
    func moviesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Movie>? { nil }
    func seriesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Series>? { nil }
    func resumePoints() async throws -> [ResumePoint] { [] }
    func reportProgress(_ p: ProgressReport) async throws {}
    func subtitles(id: String) async throws -> [SideSubtitle] { [] }
    func intro(id: String) async throws -> ClosedRange<Int64>? { nil }
}

/// An external subtitle file: `url` may hold PASS_TOKEN (the player puts the login back); `language` ISO code or nil.
public struct SideSubtitle: Equatable, Sendable {
    public var url: String, mime: String, language: String?, label: String?
    public init(url: String, mime: String, language: String?, label: String?) { self.url = url; self.mime = mime; self.language = language; self.label = label }
}

/// Where a movie (`episode` "") or episode of series `remoteId` was left: `watched`, or `positionMs` (0 and not watched = forget it).
public struct ProgressReport: Equatable, Sendable {
    public var kind: Kind, remoteId: String, episode: String, positionMs: Int64, durationMs: Int64, watched: Bool, title: String, poster: String?
    public init(kind: Kind, remoteId: String, episode: String, positionMs: Int64, durationMs: Int64, watched: Bool, title: String, poster: String?) {
        self.kind = kind; self.remoteId = remoteId; self.episode = episode; self.positionMs = positionMs; self.durationMs = durationMs
        self.watched = watched; self.title = title; self.poster = poster
    }
}

/// A part-watched movie (`episode` "") or episode of series `remoteId`, as the server last saw it (`at` epoch ms).
public struct ResumePoint: Equatable, Sendable {
    public var kind: Kind, remoteId: String, episode: String, positionMs: Int64, durationMs: Int64, at: Int64
    public init(kind: Kind, remoteId: String, episode: String, positionMs: Int64, durationMs: Int64, at: Int64) {
        self.kind = kind; self.remoteId = remoteId; self.episode = episode; self.positionMs = positionMs; self.durationMs = durationMs; self.at = at
    }
}

/// A library's titles; `changesOnly` = only those changed since the asked time, out of `total` the library holds now.
public struct LibraryPage<T: Sendable>: Sendable {
    public var items: [T], total: Int, changesOnly: Bool
    public init(items: [T], total: Int, changesOnly: Bool) { self.items = items; self.total = total; self.changesOnly = changesOnly }
}

/// An error whose message is meant for the screen.
public struct SourceError: LocalizedError, Equatable, Sendable {
    public enum Code: Sendable, Equatable { case authRejected(Int), account(String), invalidLogin, http(Int), notFound, badResponse, webPage }
    public var code: Code
    public var message: String
    public init(_ code: Code, _ message: String) { self.code = code; self.message = message }
    public var errorDescription: String? { message }
}
