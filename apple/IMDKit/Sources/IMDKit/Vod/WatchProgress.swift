import Foundation

// Port of player/WatchProgress.kt's pure parts and VodViewModel's continue-watching rules.

/// Under this, a start isn't worth remembering (and doesn't overwrite what was saved before).
public let MIN_PROGRESS_MS: Int64 = 30_000

/// Played to the end: 95 % in, or under 2 minutes (the credits) left.
public func isWatched(positionMs: Int64, durationMs: Int64) -> Bool {
    durationMs > 0 && (positionMs >= durationMs * 95 / 100 || durationMs - positionMs < 120_000)
}

/// Where a movie (`episode` "") or an episode of a series was left. `at` = epoch ms of the save.
public struct WatchRow: Equatable, Codable, Sendable {
    public var kind: Kind
    public var remoteId: String
    public var episode: String
    public var positionMs: Int64
    public var durationMs: Int64
    public var at: Int64
    public var completed: Bool
    public init(kind: Kind, remoteId: String, episode: String = "", positionMs: Int64, durationMs: Int64, at: Int64, completed: Bool) {
        self.kind = kind; self.remoteId = remoteId; self.episode = episode; self.positionMs = positionMs; self.durationMs = durationMs
        self.at = at; self.completed = completed
    }
}

/// Where a title with `row` starts: where it was left, or the start if never played or watched.
public func resumeAt(_ row: WatchRow?) -> Int64 { row.map { $0.completed ? 0 : $0.positionMs } ?? 0 }

/// The row a stop at `positionMs` of `durationMs` saves, or nil when it's too early to be worth keeping (WatchProgress.save).
public func progressRow(kind: Kind, remoteId: String, episode: String, positionMs: Int64, durationMs: Int64, ended: Bool, at: Int64) -> WatchRow? {
    let done = ended || isWatched(positionMs: positionMs, durationMs: durationMs)
    if !done && positionMs < MIN_PROGRESS_MS { return nil }
    return WatchRow(kind: kind, remoteId: remoteId, episode: episode, positionMs: done ? 0 : positionMs, durationMs: max(0, durationMs), at: at, completed: done)
}

/// The episode a series' main button plays: `resume` true = carry on from `startMs`.
public struct NextEpisode: Equatable, Sendable {
    public var episode: Episode
    public var startMs: Int64
    public var resume: Bool
}

/// The last episode in progress, else the one after the last watched (back to the first after the finale), else the first.
/// `rows` are this series' rows; rows of episodes no longer listed are ignored.
public func nextEpisode(_ episodes: [Episode], _ rows: [WatchRow]) -> NextEpisode? {
    let eps = episodes.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
    guard let first = eps.first else { return nil }
    let listed = Set(eps.map(\.remoteId))
    guard let latest = rows.filter({ listed.contains($0.episode) }).max(by: { $0.at < $1.at }),
          let i = eps.firstIndex(where: { $0.remoteId == latest.episode }) else { return NextEpisode(episode: first, startMs: 0, resume: false) }
    if !latest.completed { return NextEpisode(episode: eps[i], startMs: latest.positionMs, resume: true) }
    return NextEpisode(episode: i + 1 < eps.count ? eps[i + 1] : first, startMs: 0, resume: false)
}

/// The Next episode button shows this long before the end (#71); nothing under `NEXT_MIN_MS` long gets one.
public let NEXT_MS: Int64 = 25_000
let NEXT_MIN_MS: Int64 = 120_000

/// How far across the Next episode button its shade is (0–1); nil = not in the last `NEXT_MS`. Follows the position:
/// a pause holds it, a seek back hides it.
public func nextShade(positionMs: Int64, durationMs: Int64) -> Double? {
    guard durationMs >= NEXT_MIN_MS, positionMs >= durationMs - NEXT_MS else { return nil }
    return min(max(Double(positionMs - (durationMs - NEXT_MS)) / Double(NEXT_MS), 0), 1)
}

/// The episode after `remoteId`, into the next season; nil after the last (#71).
public func episodeAfter(_ episodes: [Episode], _ remoteId: String) -> Episode? {
    let eps = episodes.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
    guard let i = eps.firstIndex(where: { $0.remoteId == remoteId }), i + 1 < eps.count else { return nil }
    return eps[i + 1]
}

/// Skip intro shows while the position is inside the intro (#71), not in its last second (the jump would be nothing).
public func inIntro(positionMs: Int64, _ intro: ClosedRange<Int64>) -> Bool {
    positionMs >= intro.lowerBound && positionMs < intro.upperBound - 1_000
}

/// Continue watching for `kind`: movies left part-way, series with an episode in progress or one watched in the last
/// 30 days (the next is due). Newest first, one per title. `rows` any order.
public func continueWatching(_ rows: [WatchRow], kind: Kind, now: Int64) -> [String] {
    let recent = now - 30 * 24 * 3_600_000
    var seen = Set<String>()
    return rows.filter { $0.kind == kind }.sorted { $0.at > $1.at }
        .filter { seen.insert($0.remoteId).inserted }
        .filter { !$0.completed || (kind == .series && $0.at > recent) }
        .map(\.remoteId)
}

/// How far the latest play of a title got (0–1), for a poster bar; nil if never played or watched.
public func progressFraction(_ rows: [WatchRow], kind: Kind, remoteId: String) -> Double? {
    guard let r = rows.filter({ $0.kind == kind && $0.remoteId == remoteId }).max(by: { $0.at < $1.at }),
          !r.completed, r.durationMs > 0 else { return nil }
    return min(max(Double(r.positionMs) / Double(r.durationMs), 0), 1)
}
