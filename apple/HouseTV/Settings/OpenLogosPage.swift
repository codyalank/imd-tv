import SwiftUI
import IMDKit

// 1.1.0 port (setup): Settings › Channels › Channel logos › Open-source logos (ui/settings/OpenLogosPage.kt, f34e811):
// on or off, and the tv-logos countries to use; only their lists are downloaded.

/// What LogoRepository asks the app, and the page's state (SettingsViewModel.openLogos / logoMatching).
@MainActor
enum OpenLogos {
    /// Set by AppModel at launch.
    static weak var app: AppModel?
    /// The folders in use and how many logos each downloaded list has; nil until read.
    static var folders: Set<String>?
    static var counts: [String: Int] = [:]
    static var matching = false
    private static var match: Task<Void, Never>?

    static func chosen() -> Set<String>? { app?.settings.logoCountries }

    /// Every playlist's live categories' countries (CategoryDao.liveCountries); hidden ones only when asked.
    static func playlistCountries(_ includeHidden: Bool) -> [String] {
        guard let app, let store = app.store else { return [] }
        var out = Set<String>()
        for p in app.providers where !p.type.mediaServer {
            let e = app.edits.edits(p.id)
            for c in (try? store.liveCategories(provider: p.id)) ?? [] where includeHidden || !e.isCategoryHidden(.live, c.remoteId) {
                if let k = detectCountry(c.name), !k.contains(":") { out.insert(k) }
            }
        }
        return out.sorted()
    }

    /// Reads the folders in use and the lists' counts, then `done` (the page redraws).
    static func refresh(_ done: @escaping () -> Void) {
        guard let logos = app?.guide.logos else { return }
        Task {
            folders = await logos.folders()
            counts = logos.counts()
            done()
        }
    }

    /// Several changes in a row are one download and one match: the playlist in use first, then the others.
    static func matchAll(wait: UInt64 = 0, _ done: @escaping () -> Void) {
        match?.cancel()
        matching = true
        done()
        match = Task {
            try? await Task.sleep(nanoseconds: wait * 1_000_000)
            guard !Task.isCancelled, let app else { return }
            let all = app.providers.filter { !$0.type.mediaServer }
            let ps = all.filter { $0.id == app.currentId } + all.filter { $0.id != app.currentId }
            for p in ps { guard !Task.isCancelled else { return }; await app.rematchGuide(p) }
            guard !Task.isCancelled else { return }
            matching = false
            refresh(done)
        }
    }
}

extension SettingsBuilder {
    /// The row on Channel logos that opens the page.
    func openLogosRow() -> SRow {
        Rows.page("lg.open", S.s("set_a_logo_open_source"), S.s("pl_logos_expl"), value: S.s(s.logoOrder.contains(.OPEN_SOURCE) ? "set_b_on_arrow" : "set_b_off_arrow")) {
            m.push(.sub(.openLogos))
        }
    }

    func openLogosPage() -> [SRow] {
        let redraw = { [m] in m.objectWillChange.send() }
        let on = s.logoOrder.contains(.OPEN_SOURCE)
        if OpenLogos.folders == nil { OpenLogos.folders = []; OpenLogos.refresh(redraw) }
        var r = [Rows.toggle("ol.use", S.s("pl_logos_use"), S.s("pl_logos_use_expl"), on, busy: OpenLogos.matching) { use in
            set { o in
                o.logoOrder = use ? (o.logoOrder.contains(.OPEN_SOURCE) ? o.logoOrder : o.logoOrder + [.OPEN_SOURCE])
                                  : { let l = o.logoOrder.filter { $0 != .OPEN_SOURCE }; return l.isEmpty ? [.PLAYLIST] : l }()
            }
            live.reload()
            if use { OpenLogos.matchAll(redraw) }
        }]
        guard on, let now = OpenLogos.folders else { return r }
        let auto = s.logoCountries == nil
        r.append(Rows.toggle("ol.auto", S.s("set_b_automatic"), S.s("pl_logos_auto_expl"), auto) { a in setLogoCountries(redraw) { a ? nil : $0 } })
        // Countries by name in the app's language, then the regions.
        func names(_ codes: [String]) -> String {
            let n: [String] = codes.map { Locale.current.localizedString(forRegionCode: $0) ?? $0 }
            return n.sorted { $0.localizedCompare($1) == .orderedAscending }.joined(separator: ", ")
        }
        let named: [(String, String)] = LOGO_FOLDERS.filter { !LOGO_REGIONS.contains($0.key) }.map { ($0.key, names($0.value)) }
        let countries = named.sorted { $0.1.localizedCompare($1.1) == .orderedAscending }
        let regions = ["international", "caribbean", "world-africa", "world-asia", "world-europe", "world-latin-america", "world-middle-east"]
            .map { ($0, S.s(regionKey($0))) }
        for (folder, name) in countries + regions {
            let n = OpenLogos.counts[folder]
            r.append(Rows.toggle("ol.\(folder)", name, n == nil ? S.s("pl_logos_none_yet") : S.s("pl_logos_count", n!), now.contains(folder)) { use in
                setLogoCountries(redraw) { use ? $0.union([folder]) : $0.subtracting([folder]) }
            })
        }
        return r
    }

    /// nil = Automatic; switching Automatic off starts from what it covered.
    private func setLogoCountries(_ redraw: @escaping () -> Void, _ change: @escaping (Set<String>) -> Set<String>?) {
        let covered = OpenLogos.folders ?? []
        set { $0.logoCountries = change($0.logoCountries ?? covered) }
        OpenLogos.refresh(redraw)
        OpenLogos.matchAll(wait: 1_500, redraw)
    }

    private func regionKey(_ folder: String) -> String {
        switch folder {
        case "international": "pl_region_international"; case "caribbean": "pl_region_caribbean"; case "world-africa": "pl_region_africa"
        case "world-asia": "pl_region_asia"; case "world-europe": "pl_region_europe"; case "world-latin-america": "pl_region_latin_america"
        default: "pl_region_middle_east"
        }
    }
}
