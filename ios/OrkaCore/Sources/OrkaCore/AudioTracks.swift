import Foundation

/// One audio track of a movie, episode or channel, whichever player or server it comes from.
public struct AudioTrack: Codable, Hashable, Sendable, Identifiable {
    /// The player's or server's own number for it (Jellyfin stream index, AetherEngine stream index,
    /// or the position in AVPlayer's list).
    public var id: Int
    /// As the source gives it: "eng", "en", "en-US", "English"…
    public var language: String?
    /// The source's own name for the track ("English - Dolby Digital - 5.1 - Default").
    public var title: String?
    public var codec: String?
    public var channels: Int?
    public var isDefault: Bool
    public var isCommentary: Bool

    public init(id: Int, language: String? = nil, title: String? = nil, codec: String? = nil,
                channels: Int? = nil, isDefault: Bool = false, isCommentary: Bool = false) {
        self.id = id
        self.language = language
        self.title = title
        self.codec = codec
        self.channels = channels
        self.isDefault = isDefault
        self.isCommentary = isCommentary
    }

    /// Two-letter code of the track's language ("en"), nil when it has none (or "und").
    public var languageCode: String? { AudioLanguage.code(language) }

    /// What the picker shows: "English", "Spanish · Commentary", "Track 3".
    public var label: String {
        var name = AudioLanguage.name(language) ?? ""
        if name.isEmpty, let t = title, !t.isEmpty { name = t }
        if name.isEmpty { name = "Track \(id + 1)" }
        return isCommentary ? name + " · Commentary" : name
    }

    /// The smaller line under it: "AC3 5.1".
    public var detail: String? {
        var parts: [String] = []
        if let c = codec, !c.isEmpty { parts.append(c.uppercased()) }
        if let ch = channels, ch > 0 {
            parts.append(ch == 1 ? "Mono" : ch == 2 ? "Stereo" : ch == 6 ? "5.1" : ch == 8 ? "7.1" : "\(ch) ch")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Language codes and the "which track plays first" rule (Settings > Player > Audio language,
/// English unless changed; Alex, Dec 2026).
public enum AudioLanguage {
    /// UserDefaults key. "en" by default; "" = whatever the file marks as its default.
    public static let settingKey = "audio_language"
    public static let defaultCode = "en"

    /// The choices in Settings, in this order (two-letter codes).
    public static let choices: [String] = ["en", "es", "fr", "de", "it", "pt", "nl", "sv", "no", "da", "fi", "pl",
                                           "ru", "uk", "tr", "el", "ar", "he", "hi", "ja", "ko", "zh", "th", "vi"]

    /// two-letter → (English name, ISO 639-2 codes, B and T).
    private static let table: [String: (name: String, alt: [String])] = [
        "en": ("English", ["eng"]), "es": ("Spanish", ["spa"]), "fr": ("French", ["fre", "fra"]),
        "de": ("German", ["ger", "deu"]), "it": ("Italian", ["ita"]), "pt": ("Portuguese", ["por"]),
        "nl": ("Dutch", ["dut", "nld"]), "sv": ("Swedish", ["swe"]), "no": ("Norwegian", ["nor", "nob", "nno", "nb", "nn"]),
        "da": ("Danish", ["dan"]), "fi": ("Finnish", ["fin"]), "pl": ("Polish", ["pol"]), "ru": ("Russian", ["rus"]),
        "uk": ("Ukrainian", ["ukr"]), "tr": ("Turkish", ["tur"]), "el": ("Greek", ["gre", "ell"]),
        "ar": ("Arabic", ["ara"]), "he": ("Hebrew", ["heb"]), "hi": ("Hindi", ["hin"]), "ja": ("Japanese", ["jpn"]),
        "ko": ("Korean", ["kor"]), "zh": ("Chinese", ["chi", "zho", "cmn", "yue"]), "th": ("Thai", ["tha"]),
        "vi": ("Vietnamese", ["vie"]), "cs": ("Czech", ["cze", "ces"]), "hu": ("Hungarian", ["hun"]),
        "ro": ("Romanian", ["rum", "ron"]), "id": ("Indonesian", ["ind"]), "ms": ("Malay", ["may", "msa"]),
        "fa": ("Persian", ["per", "fas"]), "ta": ("Tamil", ["tam"]), "te": ("Telugu", ["tel"]),
        "bg": ("Bulgarian", ["bul"]), "hr": ("Croatian", ["hrv"]), "sr": ("Serbian", ["srp"]),
        "sk": ("Slovak", ["slo", "slk"]), "sl": ("Slovenian", ["slv"]), "ca": ("Catalan", ["cat"]),
        "tl": ("Filipino", ["tgl", "fil"]), "bn": ("Bengali", ["ben"]), "ur": ("Urdu", ["urd"]),
        "pa": ("Punjabi", ["pan"]), "is": ("Icelandic", ["ice", "isl"]), "et": ("Estonian", ["est"]),
        "lv": ("Latvian", ["lav"]), "lt": ("Lithuanian", ["lit"]),
    ]

    private static let lookup: [String: String] = {
        var out: [String: String] = [:]
        for (code, entry) in table {
            out[code] = code
            out[entry.name.lowercased()] = code
            for a in entry.alt { out[a] = code }
        }
        // Names files often use instead.
        out["castilian"] = "es"; out["latino"] = "es"; out["español"] = "es"; out["espanol"] = "es"
        out["français"] = "fr"; out["deutsch"] = "de"; out["mandarin"] = "zh"; out["cantonese"] = "zh"
        out["brazilian"] = "pt"; out["portuguese (brazil)"] = "pt"
        return out
    }()

    /// "eng", "en-US", "English", "ENG" → "en". Nil for empty, "und", "unknown" and codes it doesn't know
    /// (an unknown two-letter code is passed through as it is).
    public static func code(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !s.isEmpty else { return nil }
        if ["und", "unknown", "mis", "mul", "zxx", "qaa"].contains(s) { return nil }
        if let hit = lookup[s] { return hit }
        // "en-US", "en_GB", "pt-BR"
        if let cut = s.firstIndex(where: { $0 == "-" || $0 == "_" }) {
            s = String(s[..<cut])
            if let hit = lookup[s] { return hit }
        }
        return s.count == 2 && s.allSatisfy(\.isLetter) ? s : nil
    }

    /// English name for a code or name ("spa" → "Spanish"); nil when unknown.
    public static func name(_ raw: String?) -> String? {
        guard let c = code(raw) else { return nil }
        return table[c]?.name ?? Locale(identifier: "en").localizedString(forLanguageCode: c)
    }

    /// The track to start with: the first track in [preferred] (skipping commentary when there's another),
    /// the file's default among those, else nil (leave the file's own default playing).
    /// [preferred] empty or nil = no preference.
    public static func best(_ tracks: [AudioTrack], preferred: String?) -> AudioTrack? {
        guard let want = code(preferred) else { return nil }
        let matching = tracks.filter { $0.languageCode == want }
        guard !matching.isEmpty else { return nil }
        let main = matching.filter { !$0.isCommentary }
        let pool = main.isEmpty ? matching : main
        return pool.first(where: \.isDefault) ?? pool.first
    }

    /// The saved setting ("en" unless changed; "" = the file's default).
    public static func saved(_ defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: settingKey) ?? defaultCode
    }
}

/// One subtitle track of a movie, episode or channel (Alex, Dec 2026: pick subtitles in the player).
public struct SubtitleTrack: Codable, Hashable, Sendable, Identifiable {
    /// The player's or server's own number for it (Jellyfin stream index, AetherEngine stream index,
    /// or the position in AVPlayer's list).
    public var id: Int
    public var language: String?
    public var title: String?
    /// "subrip", "ass", "pgssub", "webvtt"…
    public var codec: String?
    public var isDefault: Bool
    public var isForced: Bool
    public var isHearingImpaired: Bool
    /// A separate file next to the video on the server (an .srt), not inside it.
    public var isExternal: Bool

    public init(id: Int, language: String? = nil, title: String? = nil, codec: String? = nil, isDefault: Bool = false,
                isForced: Bool = false, isHearingImpaired: Bool = false, isExternal: Bool = false) {
        self.id = id
        self.language = language
        self.title = title
        self.codec = codec
        self.isDefault = isDefault
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
        self.isExternal = isExternal
    }

    public var languageCode: String? { AudioLanguage.code(language) }

    /// Picture subtitles (Blu-ray PGS, DVD): the server has to draw them into the video to stream them.
    public var isImage: Bool {
        let c = (codec ?? "").lowercased()
        return ["pgssub", "pgs", "hdmv_pgs_subtitle", "dvdsub", "dvd_subtitle", "vobsub", "dvbsub", "dvb_subtitle"].contains(c)
    }

    /// "English", "English · SDH", "Spanish · Forced", "Subtitle 3".
    public var label: String {
        var name = AudioLanguage.name(language) ?? ""
        if name.isEmpty, let t = title, !t.isEmpty { name = t }
        if name.isEmpty { name = "Subtitle \(id + 1)" }
        if isForced { name += " · Forced" } else if isHearingImpaired { name += " · SDH" }
        return name
    }

    /// "SRT", "PGS · separate file".
    public var detail: String? {
        var parts: [String] = []
        if let c = codec?.lowercased(), !c.isEmpty {
            let names = ["subrip": "SRT", "srt": "SRT", "ass": "ASS", "ssa": "SSA", "webvtt": "WebVTT", "vtt": "WebVTT",
                         "mov_text": "Text", "pgssub": "PGS", "hdmv_pgs_subtitle": "PGS", "dvdsub": "DVD", "dvd_subtitle": "DVD"]
            parts.append(names[c] ?? c.uppercased())
        }
        if isExternal { parts.append("separate file") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

public enum SubtitleChoice {
    /// The track to turn on for [language] (two-letter code; nil = subtitles off): full subtitles first, then SDH,
    /// then forced ones; nil when the video has none in that language.
    public static func best(_ tracks: [SubtitleTrack], language: String?) -> SubtitleTrack? {
        guard let want = AudioLanguage.code(language) else { return nil }
        let matching = tracks.filter { $0.languageCode == want }
        return matching.first { !$0.isForced && !$0.isHearingImpaired && !$0.isImage }
            ?? matching.first { !$0.isForced && !$0.isImage }
            ?? matching.first { !$0.isForced }
            ?? matching.first
    }
}
