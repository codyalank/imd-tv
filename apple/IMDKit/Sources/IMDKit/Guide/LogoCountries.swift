import Foundation

// 1.1.0 port (setup): data/logos/LogoCountries.kt — Settings › Channel logos › Open-source logos picks the tv-logos
// countries to use; only their lists are downloaded.

/// tv-logos folders to choose from and the countries (detectCountry codes) they hold, checked against the real tree (2026-12-01).
public let LOGO_FOLDERS: [String: [String]] = [
    "albania": ["AL"], "argentina": ["AR"], "australia": ["AU"], "austria": ["AT"], "azerbaijan": ["AZ"],
    "belgium": ["BE"], "brazil": ["BR"], "bulgaria": ["BG"], "canada": ["CA"], "chile": ["CL"],
    "costa-rica": ["CR"], "croatia": ["HR"], "czech-republic": ["CZ"], "france": ["FR"], "germany": ["DE"],
    "greece": ["GR"], "hong-kong": ["HK"], "hungary": ["HU"], "india": ["IN"], "indonesia": ["ID"],
    "ireland": ["IE"], "israel": ["IL"], "italy": ["IT"], "lebanon": ["LB"], "lithuania": ["LT"],
    "luxembourg": ["LU"], "malaysia": ["MY"], "malta": ["MT"], "mexico": ["MX"], "netherlands": ["NL"],
    "new-zealand": ["NZ"], "nordic": ["DK", "FI", "IS", "NO", "SE"], "philippines": ["PH"], "poland": ["PL"],
    "portugal": ["PT"], "romania": ["RO"], "russia": ["RU"], "serbia": ["RS"], "singapore": ["SG"],
    "slovakia": ["SK"], "slovenia": ["SI"], "south-africa": ["ZA"], "spain": ["ES"], "switzerland": ["CH"],
    "turkey": ["TR"], "ukraine": ["UA"], "united-arab-emirates": ["AE"], "united-kingdom": ["GB"],
    "united-states": ["US"],
    "international": [], "caribbean": ["JM", "HT", "DO", "CU"], "world-africa": ["NG", "KE", "SN", "CI", "SO", "ET"],
    "world-asia": ["TH", "VN", "BD", "PK", "LK", "NP", "JP", "KR", "CN", "TW", "AF"],
    "world-europe": ["CY", "MK", "BA", "ME", "LV", "EE", "MD", "XK", "BY"],
    "world-latin-america": ["CO", "PE", "VE", "EC", "UY", "PY", "BO", "GT", "HN", "SV", "PA"],
    "world-middle-east": ["SA", "EG", "QA", "KW", "MA", "DZ", "TN", "JO", "IQ", "SY", "OM", "BH", "YE", "LY", "SD", "IR", "KU"],
]

/// Folders named as a region (or "International"), not by their countries.
public let LOGO_REGIONS: Set<String> = ["international", "caribbean", "world-africa", "world-asia", "world-europe", "world-latin-america", "world-middle-east"]

private let FOLDER_OF: [String: String] = {
    var m: [String: String] = [:]
    for (f, cs) in LOGO_FOLDERS { for c in cs { m[c] = f } }
    return m
}()

/// The folder of a detectCountry code; nil for none, a script or a language.
public func logoFolderOf(_ country: String?) -> String? { country.flatMap { FOLDER_OF[$0] } }

/// "Automatic": the TV's country, the playlists' countries and the international channels. `upgraded`: people who had
/// open-source logos before countries could be chosen also keep the UK and US ones they had.
public func automaticFolders(_ playlistCountries: [String], tvCountry: String?, upgraded: Bool) -> Set<String> {
    Set((playlistCountries + [tvCountry].compactMap { $0 }).compactMap(logoFolderOf)).union(["international"])
        .union(upgraded ? ["united-kingdom", "united-states"] : [])
}
