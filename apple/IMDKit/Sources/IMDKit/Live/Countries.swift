import Foundation

// The rest of data/catalogue/Countries.kt for Settings › Categories › Languages & countries: a category's country
// (GuideCountries.detect), its label, and the language it belongs to.

private let LANGUAGES: [String: String] = {
    var m: [String: String] = [:]
    func add(_ language: String, _ codes: [String]) { for c in codes { m[c] = language } }
    add("English", ["GB", "US", "CA", "AU", "IE", "NZ", "ZA", "NG", "KE", "JM", "SG"])
    add("Arabic", ["SA", "AE", "EG", "QA", "KW", "MA", "DZ", "TN", "LB", "JO", "IQ", "SY", "OM", "BH", "YE", "LY", "SD"])
    add("French", ["FR", "BE", "LU", "SN", "CI", "HT"]); add("German", ["DE", "AT", "CH"])
    add("Spanish", ["ES", "MX", "CO", "CL", "PE", "VE", "EC", "UY", "PY", "BO", "CR", "DO", "GT", "HN", "SV", "PA", "CU"])
    add("Portuguese", ["PT", "BR"]); add("Italian", ["IT"]); add("Dutch", ["NL"]); add("Polish", ["PL"]); add("Turkish", ["TR"])
    add("Hindi", ["IN"]); add("Urdu", ["PK"]); add("Bengali", ["BD"]); add("Persian", ["IR"]); add("Russian", ["RU", "BY", "KZ"])
    add("Ukrainian", ["UA"]); add("Greek", ["GR", "CY"]); add("Swedish", ["SE"]); add("Norwegian", ["NO"]); add("Danish", ["DK"])
    add("Finnish", ["FI"]); add("Romanian", ["RO", "MD"]); add("Albanian", ["AL", "XK"]); add("Serbian", ["RS", "ME", "BA"])
    add("Croatian", ["HR"]); add("Bulgarian", ["BG"]); add("Hungarian", ["HU"]); add("Czech", ["CZ"]); add("Hebrew", ["IL"])
    add("Chinese", ["CN", "HK", "TW"]); add("Japanese", ["JP"]); add("Korean", ["KR"]); add("Thai", ["TH"])
    add("Slovak", ["SK"]); add("Slovenian", ["SI"]); add("Macedonian", ["MK"]); add("Lithuanian", ["LT"]); add("Latvian", ["LV"])
    add("Estonian", ["EE"]); add("Icelandic", ["IS"]); add("Maltese", ["MT"]); add("Armenian", ["AM"]); add("Georgian", ["GE"])
    add("Azerbaijani", ["AZ"]); add("Kurdish", ["KU"]); add("Pashto", ["AF"]); add("Filipino", ["PH"]); add("Indonesian", ["ID"])
    add("Malay", ["MY"]); add("Vietnamese", ["VN"]); add("Somali", ["SO"]); add("Amharic", ["ET"]); add("Sinhala", ["LK"]); add("Nepali", ["NP"])
    return m
}()

private let SCRIPT_LANGUAGES = ["Arab": "Arabic", "Cyrl": "Russian", "Grek": "Greek", "Hebr": "Hebrew", "Hani": "Chinese", "Jpan": "Japanese",
                                "Hang": "Korean", "Thai": "Thai", "Deva": "Hindi", "Beng": "Bengali", "Taml": "Tamil", "Guru": "Punjabi",
                                "Armn": "Armenian", "Geor": "Georgian"]

/// A category's country from its name: an ISO code, "lang:<Language>", "script:<Tag>", or nil.
public func detectCountry(_ categoryName: String) -> String? { GuideCountries.detect(categoryName) }

public func countryLabel(_ country: String?) -> String { GuideCountries.label(country) }

/// The English name of the country's language ("Other" when none is known).
public func languageOf(_ country: String?) -> String {
    guard let c = country else { return "Other" }
    if c.hasPrefix("script:") { return SCRIPT_LANGUAGES[String(c.dropFirst(7))] ?? "Other" }
    if c.hasPrefix("lang:") { return String(c.dropFirst(5)) }
    return LANGUAGES[c] ?? "Other"
}

/// Kept by "Match TV language": that language, or none detected (generic names like "NETFLIX SERIES").
public func matchesLanguage(_ country: String?, _ language: String) -> Bool {
    let l = languageOf(country)
    return l == language || l == "Other"
}

/// Languages A–Z ("Other" last), each with its countries A–Z by label; `shown` = any of the country's categories is.
public struct LanguageRow: Equatable, Sendable {
    public struct CountryRow: Equatable, Sendable { public var country: String?; public var label: String; public var shown: Bool }
    public var language: String
    public var countries: [CountryRow]
}

public func languageRows(_ cats: [(name: String, hidden: Bool)]) -> [LanguageRow] {
    var byCountry: [String?: Bool] = [:]
    for c in cats { let k = detectCountry(c.name); byCountry[k] = (byCountry[k] ?? false) || !c.hidden }
    var byLang: [String: [LanguageRow.CountryRow]] = [:]
    for (k, shown) in byCountry { byLang[languageOf(k), default: []].append(.init(country: k, label: countryLabel(k), shown: shown)) }
    return byLang.map { LanguageRow(language: $0.key, countries: $0.value.sorted { $0.label < $1.label }) }
        .sorted { ($0.language == "Other") != ($1.language == "Other") ? $1.language == "Other" : $0.language < $1.language }
}
