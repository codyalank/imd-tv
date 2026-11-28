import Foundation
import IMDKit

/// The user's own live-TV data (favourites, recently watched, hidden, renamed): small, so it lives in UserDefaults —
/// the one place on tvOS that isn't purged. Keyed by channel key "providerId\u{1}remoteId".
@MainActor
final class UserStore: ObservableObject {
    struct Data: Codable {
        var favourites: [String] = []          // newest last; order = Favourites order
        var recents: [String: Double] = [:]    // key -> watched at
        var hidden: Set<String> = []
        var names: [String: String] = [:]      // custom names
        var numbers: [String: Int] = [:]       // custom numbers
        var hiddenCategories: Set<String> = [] // "providerId\u{1}categoryRemoteId"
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
    /// Newest first.
    var recentKeys: [String] { data.recents.sorted { $0.value > $1.value }.map(\.key) }
    func hide(_ k: String) { data.hidden.insert(k); save() }
    func unhideAll() { data.hidden.removeAll(); save() }
    func rename(_ k: String, _ name: String?) { data.names[k] = name?.trimmingCharacters(in: .whitespaces).nilIfEmptyString; save() }
    func setNumber(_ k: String, _ n: Int?) { data.numbers[k] = n; save() }
    func hideCategory(_ k: String) { data.hiddenCategories.insert(k); save() }
    func toggleVodFavourite(_ k: String) {
        if let i = data.vodFavourites.firstIndex(of: k) { data.vodFavourites.remove(at: i) } else { data.vodFavourites.append(k) }
        save()
    }
    func setProgress(_ k: String, _ p: VodProgress?) { data.progress[k] = p; save() }
}

extension String { var nilIfEmptyString: String? { isEmpty ? nil : self } }
