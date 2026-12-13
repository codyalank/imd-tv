import SwiftUI
import IMDKit

/// Top-level tabs (ui/Common.kt Tab). Recordings is Android-only (no background work or storage on tvOS).
enum Tab: String, CaseIterable, Identifiable {
    case SEARCH, LIVE, HOUSE, MOVIES, SERIES, SPORTS, SETTINGS
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .SEARCH: "ic_tab_search"; case .LIVE: "ic_tab_live"; case .HOUSE: "ic_tab_house"; case .MOVIES: "ic_tab_movies"
        case .SERIES: "ic_tab_series"; case .SPORTS: "ic_tab_sports"; case .SETTINGS: "ic_tab_settings"
        }
    }
    var label: String {
        switch self {
        case .SEARCH: S.s("live_tab_search"); case .LIVE: S.s("live_tab_live"); case .HOUSE: S.s("live_tab_house")
        case .MOVIES: S.s("live_tab_movies"); case .SERIES: S.s("live_tab_series"); case .SPORTS: S.s("live_tab_sports")
        case .SETTINGS: S.s("live_tab_settings")
        }
    }
}

/// The screen stack (AppViewModel.Screen).
enum Screen: Equatable {
    case loading
    case setup(editId: String?)
    /// Follower-only first-run screen (feat/tvos): two fields, Relay URL + Room name, no Add-playlist gate.
    case followerSetup
    case settings(group: String?)
    case live, vod, search, sports, house
    case sportsMatch(id: String)
    case detail(VodRef)
    case player(title: String, live: Bool)
}

/// A movie or series to open (VodItem).
struct VodRef: Equatable, Hashable {
    var provider: String
    var kind: Kind
    var remoteId: String
    var name: String
    var poster: String?
}

enum RootBack { case focusMenu, showHint, exit }

/// Back with nothing else to close (AppViewModel.rootBack).
func rootBack(_ top: Screen, menuFocused: Bool, hintShowing: Bool, confirmExit: Bool) -> RootBack {
    if !confirmExit || ![Screen.live, .vod, .search, .sports].contains(top) { return .exit }
    if !menuFocused { return .focusMenu }
    if !hintShowing { return .showHint }
    return .exit
}

@MainActor
final class AppState: ObservableObject {
    @Published var stack: [Screen] = [.loading]
    @Published var tab: Tab = .LIVE
    /// The top nav holds the focus (the screen below it doesn't).
    @Published var menuFocused = false
    @Published var menuIndex = 1
    @Published var exitHint = false

    var top: Screen { stack.last ?? .loading }

    func push(_ s: Screen) { stack.append(s) }

    func selectTab(_ t: Tab) {
        tab = t
        switch t {
        case .LIVE: stack = [.live]
        case .MOVIES, .SERIES: stack = [.vod]
        case .SEARCH: stack = [.search]
        case .SPORTS: stack = [.sports]
        case .HOUSE: stack = [.live, .house]
        case .SETTINGS: stack = [.live, .settings(group: nil)]
        }
    }

    /// Pops one screen; false at the root.
    @discardableResult
    func back() -> Bool {
        guard stack.count > 1 else { return false }
        stack.removeLast()
        if case .live = top { tab = .LIVE }
        return true
    }

    func playFullScreen(_ title: String, live: Bool) { push(.player(title: title, live: live)) }
}
