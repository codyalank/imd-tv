import Foundation
import IMDKit

/// The user's own live-TV data (favourites, recently watched, hidden, renamed): small, so it lives in UserDefaults —
/// the one place on tvOS that isn't purged. Keyed by channel key "providerId\u{1}remoteId".
@MainActor
final class UserStore: ObservableObject {
    struct Data: Codable {
        var favourites: [String] = []          // newest last; order = Favourites order
        var recents: [String: Double] = [:]    // key -> watched at
        // Before EditsStore (App/ChannelEdits.swift): read once and moved there.
        var hidden: Set<String> = []
        var names: [String: String] = [:]
        var numbers: [String: Int] = [:]
        var hiddenCategories: Set<String> = []
        var vodFavourites: [String] = []
        var progress: [String: VodProgress] = [:]
    }
    struct VodProgress: Codable, Equatable { var positionMs: Int64; var durationMs: Int64; var at: Double; var title: String; var poster: String?; var watched: Bool }

    @Published private(set) var data = Data()
    private let key = "userStore.v1"

    init() {
        if let d = UserDefaults.standard.data(forKey: key), let v = try? JSONDecoder().decode(Data.self, from: d) { data = v }
    }

    private func save() {
        do { UserDefaults.standard.set(try JSONEncoder().encode(data), forKey: key) }
        catch { NSLog("HouseTV: user data not saved: %@", "\(error)") }
    }

    nonisolated static func key(_ provider: String, _ remoteId: String) -> String { provider + "\u{1}" + remoteId }

    func isFavourite(_ k: String) -> Bool { data.favourites.contains(k) }
    func toggleFavourite(_ k: String) {
        if let i = data.favourites.firstIndex(of: k) { data.favourites.remove(at: i) } else { data.favourites.append(k) }
        save()
    }
    func setFavouriteOrder(_ keys: [String]) { data.favourites = keys; save() }
    func watched(_ k: String) {
        data.recents[k] = Date().timeIntervalSince1970
        if data.recents.count > 40 { // keep the newest 40
            for (old, _) in data.recents.sorted(by: { $0.value < $1.value }).prefix(data.recents.count - 40) { data.recents[old] = nil }
        }
        save()
    }
    /// Clear every recently-watched entry (Settings › Channels › Clear recently watched).
    func clearRecents() { data.recents = [:]; save() }
    /// Newest first.
    var recentKeys: [String] { data.recents.sorted { $0.value > $1.value }.map(\.key) }
    /// The channel edits kept here before EditsStore, handed over once and cleared.
    func takeLegacyEdits() -> (hidden: Set<String>, names: [String: String], numbers: [String: Int], hiddenCategories: Set<String>) {
        let out = (data.hidden, data.names, data.numbers, data.hiddenCategories)
        if out.0.isEmpty && out.1.isEmpty && out.2.isEmpty && out.3.isEmpty { return out }
        data.hidden = []; data.names = [:]; data.numbers = [:]; data.hiddenCategories = []
        save()
        return out
    }
    /// Favourites of one playlist (keys "providerId\u{1}remoteId"), in their order.
    func favourites(of provider: String) -> [String] {
        data.favourites.compactMap { k in k.hasPrefix(provider + "\u{1}") ? String(k.dropFirst(provider.count + 1)) : nil }
    }
    /// A sync mirror: the playlist's favourites become `remoteIds` (in order); other playlists' stay.
    func replaceFavourites(of provider: String, live remoteIds: [String], vod: [(kind: String, remoteId: String)]) {
        data.favourites = data.favourites.filter { !$0.hasPrefix(provider + "\u{1}") } + remoteIds.map { UserStore.key(provider, $0) }
        data.vodFavourites = data.vodFavourites.filter { !$0.hasPrefix(provider + "\u{1}") } + vod.map { provider + "\u{1}" + $0.kind + "\u{1}" + $0.remoteId }
        save()
    }
    func toggleVodFavourite(_ k: String) {
        if let i = data.vodFavourites.firstIndex(of: k) { data.vodFavourites.remove(at: i) } else { data.vodFavourites.append(k) }
        save()
    }
    func setProgress(_ k: String, _ p: VodProgress?) { data.progress[k] = p; save() }
}

extension String { var nilIfEmptyString: String? { isEmpty ? nil : self } }
