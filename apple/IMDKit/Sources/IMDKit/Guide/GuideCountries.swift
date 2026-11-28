import Foundation

/// The parts of catalogue/Countries.kt the guide and logo code need: country detection from a name prefix (sibling
/// borrowing) and the country's English label (tv-logos folders). Internal and prefixed so a full Countries port elsewhere
/// in IMDKit doesn't collide.
enum GuideCountries {
    static let labels: [String: String] = {
        var m: [String: String] = [:]
        let pairs: [(String, String)] = [
            ("GB", "United Kingdom"), ("US", "United States"), ("CA", "Canada"), ("AU", "Australia"), ("IE", "Ireland"), ("NZ", "New Zealand"),
            ("SA", "Arabic"), ("AE", "United Arab Emirates"), ("EG", "Egypt"), ("QA", "Qatar"), ("KW", "Kuwait"), ("MA", "Morocco"),
            ("DZ", "Algeria"), ("TN", "Tunisia"), ("LB", "Lebanon"), ("JO", "Jordan"), ("IQ", "Iraq"), ("SY", "Syria"), ("OM", "Oman"),
            ("BH", "Bahrain"), ("YE", "Yemen"), ("LY", "Libya"), ("SD", "Sudan"),
            ("FR", "France"), ("BE", "Belgium"), ("DE", "Germany"), ("AT", "Austria"), ("CH", "Switzerland"), ("ES", "Spain"), ("MX", "Mexico"),
            ("PT", "Portugal"), ("BR", "Brazil"), ("IT", "Italy"), ("NL", "Netherlands"), ("PL", "Poland"), ("TR", "Turkey"), ("IN", "India"),
            ("PK", "Pakistan"), ("BD", "Bangladesh"), ("IR", "Iran"), ("RU", "Russia"), ("UA", "Ukraine"), ("GR", "Greece"), ("SE", "Sweden"),
            ("NO", "Norway"), ("DK", "Denmark"), ("FI", "Finland"), ("RO", "Romania"), ("AL", "Albania"), ("RS", "Serbia"), ("HR", "Croatia"),
            ("BG", "Bulgaria"), ("HU", "Hungary"), ("CZ", "Czechia"), ("IL", "Israel"), ("CN", "China"), ("JP", "Japan"), ("KR", "South Korea"),
            ("TH", "Thailand"),
            ("ZA", "South Africa"), ("NG", "Nigeria"), ("KE", "Kenya"), ("JM", "Jamaica"),
            ("CO", "Colombia"), ("CL", "Chile"), ("PE", "Peru"), ("VE", "Venezuela"), ("EC", "Ecuador"), ("UY", "Uruguay"), ("PY", "Paraguay"),
            ("BO", "Bolivia"), ("CR", "Costa Rica"), ("DO", "Dominican Republic"), ("GT", "Guatemala"), ("HN", "Honduras"), ("SV", "El Salvador"),
            ("PA", "Panama"), ("CU", "Cuba"), ("LU", "Luxembourg"), ("SN", "Senegal"), ("CI", "Ivory Coast"), ("HT", "Haiti"), ("CY", "Cyprus"),
            ("XK", "Kosovo"), ("ME", "Montenegro"), ("BA", "Bosnia and Herzegovina"), ("MD", "Moldova"), ("BY", "Belarus"), ("KZ", "Kazakhstan"),
            ("HK", "Hong Kong"), ("TW", "Taiwan"), ("SG", "Singapore"), ("SK", "Slovakia"), ("SI", "Slovenia"), ("MK", "North Macedonia"),
            ("LT", "Lithuania"), ("LV", "Latvia"), ("EE", "Estonia"), ("IS", "Iceland"), ("MT", "Malta"), ("AM", "Armenia"), ("GE", "Georgia"),
            ("AZ", "Azerbaijan"), ("KU", "Kurdistan"), ("AF", "Afghanistan"), ("PH", "Philippines"), ("ID", "Indonesia"), ("MY", "Malaysia"),
            ("VN", "Vietnam"), ("SO", "Somalia"), ("ET", "Ethiopia"), ("LK", "Sri Lanka"), ("NP", "Nepal"),
        ]
        for (c, l) in pairs { m[c] = l }
        return m
    }()

    static let aliases: [String: String] = ["UK": "GB", "USA": "US", "AR": "SA", "ARAB": "SA", "KSA": "SA", "UAE": "AE", "EN": "GB",
        "EXYU": "RS", "YU": "RS", "CYP": "CY", "LAT": "MX", "LATN": "MX", "CG": "ME", "SR": "RS", "IRL": "IE", "SRB": "RS", "CRO": "HR",
        "SLO": "SI", "BIH": "BA", "MKD": "MK"]

    /// ISO 15924 tag, label, and the scalar ranges standing in for java.lang.Character.UnicodeScript.
    static let scripts: [(tag: String, label: String, ranges: [ClosedRange<UInt32>])] = [
        ("Arab", "Arabic", [0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF]),
        ("Cyrl", "Cyrillic", [0x0400...0x052F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F]),
        ("Grek", "Greek", [0x0370...0x03FF, 0x1F00...0x1FFF]),
        ("Hebr", "Hebrew", [0x0590...0x05FF, 0xFB1D...0xFB4F]),
        ("Hani", "Chinese", [0x2E80...0x2FDF, 0x3005...0x3007, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F]),
        ("Jpan", "Japanese", [0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F]),
        ("Hang", "Korean", [0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7AF, 0xD7B0...0xD7FF]),
        ("Thai", "Thai", [0x0E00...0x0E7F]),
        ("Deva", "Devanagari", [0x0900...0x097F, 0xA8E0...0xA8FF]),
        ("Beng", "Bengali", [0x0980...0x09FF]),
        ("Taml", "Tamil", [0x0B80...0x0BFF]),
        ("Guru", "Gurmukhi", [0x0A00...0x0A7F]),
        ("Armn", "Armenian", [0x0530...0x058F]),
        ("Geor", "Georgian", [0x10A0...0x10FF, 0x2D00...0x2D2F]),
    ]

    static let noise = GuideRegex(#"^(?:4K|UHD|FHD|HD)\s*[-|:]\s*"#)
    /// Optional opener, an upper-case 2–4 letter code not followed by another letter, then the next non-space char.
    static let prefix = GuideRegex(#"^([\[(|]?)\s*([A-Z]{2,4})(?![A-Za-z])\s*(\S?)"#)
    static let separators: Set<Character> = ["|", ":", "-", "]", ")"]
    /// "ENGLISH SERIES", "TURKISH ATV SERIES": a language named in the category, with no country.
    static let languageWord = GuideRegex(#"\b(ENGLISH|ARABIC|TURKISH|FRENCH|GERMAN|SPANISH|ITALIAN|PORTUGUESE|DUTCH|POLISH|HINDI|URDU|PERSIAN|RUSSIAN|GREEK|ALBANIAN|KURDISH|CHINESE|JAPANESE|KOREAN)\b"#, ignoreCase: true)

    /// Port of `detectCountry`: an ISO code, `lang:<Language>`, `script:<Tag>`, or nil.
    static func detect(_ categoryName: String) -> String? {
        var s = categoryName.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = noise.firstRange(s)
        if let n { s = String(s[n.upperBound...]) }
        if let g = prefix.firstGroups(s) {
            let opener = g[1] ?? "", code = g[2] ?? "", next = g[3] ?? ""
            let country = aliases[code] ?? (labels[code] != nil ? code : nil)
            // A bare "CODE " only counts after noise like "4K-", so "USA Network" stays nil.
            if let country, !opener.isEmpty || (next.first.map { separators.contains($0) } ?? false) || n != nil { return country }
        }
        if let w = languageWord.firstGroups(categoryName)?[0] { return "lang:" + w.lowercased().capitalized }
        return dominantScript(categoryName)
    }

    static func dominantScript(_ s: String) -> String? {
        var letters = 0
        var counts: [String: Int] = [:]
        var order: [String] = []
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: break
            default: continue
            }
            letters += 1
            if let sc = scripts.first(where: { $0.ranges.contains { $0.contains(u.value) } }) {
                if counts[sc.tag] == nil { order.append(sc.tag) }
                counts[sc.tag, default: 0] += 1
            }
        }
        guard let best = order.max(by: { counts[$0]! < counts[$1]! }) else { return nil }
        return counts[best]! * 2 >= letters ? "script:\(best)" : nil
    }

    /// Port of `countryLabel`.
    static func label(_ country: String?) -> String {
        guard let country else { return "Other" }
        if country.hasPrefix("script:") {
            let tag = String(country.dropFirst("script:".count))
            return scripts.first { $0.tag == tag }.map { "\($0.label) script" } ?? country
        }
        if country.hasPrefix("lang:") { return "Any country" }
        return labels[country] ?? country
    }
}
