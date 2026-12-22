import Foundation

/// Finds a playlist by its spoken name: exact, emoji description, part of the name, then a small mishearing.
public enum PlaylistMatcher {
    public enum Match: Equatable { case one(String), many([String]), missing }

    private static let emoji: [(words: [String], glyphs: String)] = [
        (["taç", "touch", "kral", "kraliçe"], "👑"), (["ay", "hilal", "gece"], "🌙🌚🌛🌜🌕"), (["şimşek", "yıldırım"], "⚡"),
        (["suşi"], "🍣"), (["yaprak"], "🍃🍂🍁🌿"), (["fare"], "🐁🐭"), (["kas", "kol", "pazı"], "💪"), (["ateş", "alev"], "🔥"),
        (["kalp"], "❤💙💚💛💜🖤🤍🧡💖💔🩷"), (["yıldız"], "⭐🌟✨"), (["güneş"], "☀🌞🌅"), (["araba", "otomobil"], "🚗🏎🚙"),
        (["uçak"], "✈🛫"), (["deniz", "dalga"], "🌊"), (["palmiye", "tatil"], "🌴🏝🏖"), (["kitap", "ders"], "📚📖"),
        (["kulaklık"], "🎧"), (["nota", "müzik"], "🎵🎶"), (["gitar"], "🎸"), (["piyano"], "🎹"), (["mikrofon"], "🎤🎙"),
        (["parti", "konfeti"], "🎉🥳🎊"), (["dans"], "💃🕺🪩"), (["kahve"], "☕"), (["çiçek", "gül"], "🌸🌹🌺🌷🌻"),
        (["kar", "kış"], "❄☃⛄"), (["yağmur"], "🌧☔"), (["kurt"], "🐺"), (["kedi"], "🐱🐈"), (["köpek"], "🐶🐕"),
        (["aslan"], "🦁"), (["kelebek"], "🦋"), (["kurukafa", "kafatası", "iskelet"], "💀☠"), (["hayalet"], "👻"),
        (["şeytan"], "😈👿"), (["uyku"], "😴💤"), (["ağlayan", "üzgün"], "😢😭🥲"), (["gülen"], "😂😄😊"), (["roket"], "🚀"),
        (["oyun", "joystick"], "🎮🕹"), (["top", "futbol"], "🏈⚽"), (["kovboy"], "🤠"), (["türkiye", "türk bayrağı"], "🇹🇷"),
        (["rusya"], "🇷🇺"), (["amerika"], "🇺🇸"), (["para"], "💰💸🤑"), (["elmas"], "💎"), (["dünya"], "🌍🌎🌏"),
    ]

    private static func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{FE0F}", with: "") }

    public static func find(_ spoken: String, in names: [String]) -> Match {
        let query = plain(spoken).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return .missing }
        func result(_ found: [String]) -> Match? {
            var seen = Set<String>()
            let unique = found.filter { seen.insert($0).inserted }
            return unique.isEmpty ? nil : (unique.count == 1 ? .one(unique[0]) : .many(Array(unique.prefix(5))))
        }
        if let match = result(names.filter { WakeWord.fold(plain($0)) == WakeWord.fold(query) || plain($0) == query }) { return match }
        let whole = SongMatcher.key(query)
        if !whole.isEmpty, let match = result(names.filter { SongMatcher.key($0) == whole }) { return match }

        var words = WakeWord.fold(query).split(separator: " ").map(String.init)
        if let i = words.firstIndex(where: { $0.hasPrefix("emoji") }) {
            let wanted = words[..<i].joined(separator: " ")
            guard let entry = emoji.first(where: { $0.words.contains(wanted) || $0.words.contains(words[..<i].last ?? "") }) else { return .missing }
            // Flags are two scalars but one character, so characters are compared, not scalars.
            let glyphs = Set(entry.glyphs)
            return result(names.filter { !glyphs.isDisjoint(with: Set(plain($0))) }) ?? .missing
        }
        if whole.isEmpty { return result(names.filter { plain($0).contains(query) }) ?? .missing }

        words.removeAll { ["olan", "adlı", "isimli", "benim", "playlist", "playlisti", "playlistim", "playlistimi", "playlist'i", "listesi", "listesini", "listem", "listemi", "çalma"].contains($0) }
        let key = SongMatcher.key(words.joined())
        guard key.count >= 2 else { return .missing }
        if let match = result(names.filter { SongMatcher.key($0) == key }) { return match }
        if key.count >= 3, let match = result(names.filter { SongMatcher.key($0).contains(key) }) { return match }
        return result(names.filter { SongMatcher.close(key, SongMatcher.key($0), correction: true) }) ?? .missing
    }
}

extension SongOption {
    /// The same title by several artists: if exactly one of them is an artist the user already listens to, take it.
    public static func familiar(_ options: [SongOption], artists: [String]) -> SongOption? {
        guard options.count > 1, let first = options.first,
              options.allSatisfy({ SongMatcher.key($0.title) == SongMatcher.key(first.title) }) else { return nil }
        let known = Set(artists.map(SongMatcher.key).filter { !$0.isEmpty })
        let matches = options.filter { known.contains(SongMatcher.key($0.artist)) }
        return Set(matches.map { SongMatcher.key($0.artist) }).count == 1 ? matches.first : nil
    }
}

/// Fixed controls for the YouTube video that is already open. No text from the user or a page reaches the page script.
public enum VideoAction: Equatable {
    case next, fullscreen, restart, seek(Int), mute(Bool), speed(Double)

    public static let toolNames = ["sonraki_video", "tam_ekran", "bastan", "sar", "sesi_kapat", "sesi_ac", "hiz"]

    public var tool: (name: String, value: String) {
        switch self {
        case .next: return ("sonraki_video", "")
        case .fullscreen: return ("tam_ekran", "")
        case .restart: return ("bastan", "")
        case .seek(let seconds): return ("sar", String(seconds))
        case .mute(let on): return (on ? "sesi_kapat" : "sesi_ac", "")
        case .speed(let rate): return ("hiz", String(rate))
        }
    }

    public static func from(tool name: String, value: String) -> VideoAction? {
        switch name {
        case "sonraki_video": return .next
        case "tam_ekran": return .fullscreen
        case "bastan": return .restart
        case "sesi_kapat": return .mute(true)
        case "sesi_ac": return .mute(false)
        case "sar":
            guard let seconds = Int(value), seconds != 0, abs(seconds) <= 7200 else { return nil }
            return .seek(seconds)
        case "hiz":
            guard let rate = Double(value.replacingOccurrences(of: ",", with: ".")), (0.25...2).contains(rate) else { return nil }
            return .speed(rate)
        default: return nil
        }
    }

    private static let numbers: [String: Double] = ["bir": 1, "iki": 2, "üç": 3, "dört": 4, "beş": 5, "altı": 6, "yedi": 7, "sekiz": 8, "dokuz": 9,
        "on": 10, "yirmi": 20, "otuz": 30, "kırk": 40, "elli": 50, "altmış": 60, "doksan": 90, "yarım": 0.5, "buçuk": 0.5, "normal": 1]

    private static func number(_ text: String) -> Double? {
        if let value = Double(text.replacingOccurrences(of: ",", with: ".")) { return value }
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }
        var total = 0.0
        for word in words {
            guard let value = numbers[word] else { return nil }
            total += value
        }
        return total
    }

    public static func parse(_ input: String) -> VideoAction? {
        var raw = input
        if case .command(let rest) = WakeWord.parse(input) { raw = rest }
        var q = raw.lowercased(with: Locale(identifier: "tr_TR")).trimmingCharacters(in: CharacterSet(charactersIn: " .!?…,\n"))
        q = q.replacingOccurrences(of: #",(?=\s)"#, with: "", options: .regularExpression)
        q = q.replacingOccurrences(of: #"^(?:şimdi |lütfen |bu )+|\s+(?:lütfen|misin|mısın|musun)$"#, with: "", options: .regularExpression)
        func groups(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$"),
                  let match = regex.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)) else { return nil }
            return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: q).map { String(q[$0]) } ?? "" }
        }
        if groups(#"(?:sonraki|sıradaki|diğer) video(?:ya|yu)?(?: (?:geç|aç|oynat|geçer|açar))?"#) != nil { return .next }
        if groups(#"(?:videoyu )?tam ekran(?: (?:yap|aç|yapar|moduna geç))?"#) != nil { return .fullscreen }
        if groups(#"(?:videoyu |video )?(?:en )?baştan (?:başlat|oynat|başlatır|al)|videoyu başa sar"#) != nil { return .restart }
        if groups(#"(?:videonun |videoyu )?(?:sesini|sesi) (?:kapat|kapatır)|videoyu sessize al"#) != nil { return .mute(true) }
        if groups(#"(?:videonun |videoyu )?(?:sesini|sesi) (?:aç|açar|geri aç)"#) != nil { return .mute(false) }
        if let g = groups(#"(?:videoyu )?(?:(.+?) (saniye|dakika) )?(ileri|geri) (?:sar|al|git|sarar|alır)"#) {
            var seconds = 10.0
            if !g[0].isEmpty {
                guard let value = number(g[0]) else { return nil }
                seconds = value * (g[1] == "dakika" ? 60 : 1)
            }
            return from(tool: "sar", value: String(Int(seconds) * (g[2] == "geri" ? -1 : 1)))
        }
        if let g = groups(#"(?:videonun |videoyu )?(?:oynatma )?hızı(?:nı)? (.+?)(?: kat| x)? (?:yap|yapar)"#), let rate = number(g[0]) {
            return from(tool: "hiz", value: String(rate))
        }
        return nil
    }
}

public enum SettingsCategory: Int, CaseIterable {
    case general, voice, listening, personality, memory, learning, media, privacy, permissions, performance, updates, developer

    public var title: String {
        switch self {
        case .general: return "Genel"
        case .voice: return "Ses"
        case .listening: return "Dinleme"
        case .personality: return "Kişilik"
        case .memory: return "Hafıza"
        case .learning: return "Öğrenme"
        case .media: return "Medya"
        case .privacy: return "Gizlilik"
        case .permissions: return "İzinler"
        case .performance: return "Performans"
        case .updates: return "Güncellemeler"
        case .developer: return "Geliştirici"
        }
    }
}

extension Settings {
    /// Ignore clearly different voices. Needs a voice profile; never used as an approval.
    public var onlyMyVoice: Bool {
        get { defaults.bool(forKey: "onlyMyVoice") }
        set { defaults.set(newValue, forKey: "onlyMyVoice") }
    }
    /// Guests may talk to ATLAS: the voice check is paused.
    public var guestMode: Bool {
        get { defaults.bool(forKey: "guestMode") }
        set { defaults.set(newValue, forKey: "guestMode") }
    }
    public var checksSpeaker: Bool { onlyMyVoice && !guestMode }

    /// The small ATLAS orb that floats above other windows.
    public var floatingOrb: Bool {
        get { defaults.bool(forKey: "floatingOrb") }
        set { defaults.set(newValue, forKey: "floatingOrb") }
    }
}

extension Diagnostics {
    /// Sums `ps -o %cpu=,rss=` lines. nil when nothing could be read, so the panel says so instead of showing 0.
    public static func usage(psOutput: String) -> (cpu: Double, megabytes: Int)? {
        let rows = psOutput.split(separator: "\n").compactMap { line -> (Double, Double)? in
            let parts = line.split(separator: " ")
            guard parts.count == 2, let cpu = Double(parts[0].replacingOccurrences(of: ",", with: ".")), let kilobytes = Double(parts[1]) else { return nil }
            return (cpu, kilobytes)
        }
        guard !rows.isEmpty else { return nil }
        return (rows.reduce(0) { $0 + $1.0 }, Int((rows.reduce(0) { $0 + $1.1 } / 1024).rounded()))
    }

    /// Tool name and kind of failure only; messages can contain what the user asked for.
    public static func failures(_ log: FailureLog) -> String {
        guard !log.recent.isEmpty else { return "yok" }
        return log.recent.suffix(4).map { entry in
            let kind: String
            switch entry.kind {
            case .permission: kind = "izin yok"
            case .network: kind = "bağlantı"
            case .notFound: kind = "bulunamadı"
            case .timeout: kind = "zaman aşımı"
            case .cancelled: kind = "iptal"
            case .unknown: kind = "hata"
            }
            return entry.tool + ": " + kind
        }.joined(separator: ", ")
    }
}
