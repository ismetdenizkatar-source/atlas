import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RadioStation: Codable, Equatable {
    public let id: String
    public let name: String
    public let url: String
    public let clicks: Int
    public init(id: String, name: String, url: String, clicks: Int) { self.id = id; self.name = name; self.url = url; self.clicks = clicks }
}

public struct RadioGenre: Equatable {
    /// How ATLAS says it: "haber".
    public let title: String
    /// Label in the directory, which is English for the most part.
    public let tag: String
    /// Only stations from Turkey make sense, so nothing foreign is offered instead.
    public let local: Bool

    static let all: [(words: [String], genre: RadioGenre)] = [
        (["haber", "haberler", "haberleri", "haberi", "son dakika"], RadioGenre(title: "haber", tag: "news", local: true)),
        (["spor", "maç", "futbol"], RadioGenre(title: "spor", tag: "sports", local: true)),
        (["türkü", "türküler", "halk müziği", "thm"], RadioGenre(title: "türkü", tag: "folk", local: true)),
        (["sanat müziği", "tsm"], RadioGenre(title: "sanat müziği", tag: "tsm", local: true)),
        (["arabesk"], RadioGenre(title: "arabesk", tag: "arabesk", local: true)),
        (["türkçe pop", "pop"], RadioGenre(title: "pop", tag: "pop", local: false)),
        (["slow", "yavaş", "aşk"], RadioGenre(title: "slow", tag: "slow", local: false)),
        (["nostalji", "eskiler", "oldies"], RadioGenre(title: "nostalji", tag: "oldies", local: false)),
        (["caz", "jazz"], RadioGenre(title: "caz", tag: "jazz", local: false)),
        (["klasik", "klasik müzik"], RadioGenre(title: "klasik", tag: "classical", local: false)),
        (["rock"], RadioGenre(title: "rock", tag: "rock", local: false)),
        (["elektronik", "dans", "house"], RadioGenre(title: "elektronik", tag: "electronic", local: false)),
        (["lofi", "lo-fi", "sakin", "chill"], RadioGenre(title: "sakin", tag: "chillout", local: false)),
        (["rap", "hip hop"], RadioGenre(title: "rap", tag: "hiphop", local: false)),
    ]

    static func named(_ text: String) -> RadioGenre? {
        let q = WakeWord.fold(text)
        return all.first { $0.words.contains(q) }?.genre
    }
}

public enum RadioCommand: Equatable {
    case resume, station(String), genre(RadioGenre), stop, next, previous, playing, favorite, unfavorite, favorites

    public static func parse(_ input: String, active: Bool) -> RadioCommand? {
        var text = input
        if case .command(let rest) = WakeWord.parse(text) { text = rest }
        let q = SpeechText.collapse(text.lowercased(with: Locale(identifier: "tr_TR"))
            .replacingOccurrences(of: #"[!?…,]|[.](?=\s|$)"#, with: " ", options: .regularExpression))
        func match(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$"),
                  let m = regex.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)) else { return nil }
            return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: q).map { String(q[$0]) } ?? "" }
        }
        if match(#"radyo(?:yu)? (?:kapat|durdur|sustur|kes)|haberleri (?:kapat|durdur)"#) != nil { return .stop }
        // While the radio plays, "müziği durdur" can only mean the radio.
        if active, match(#"(?:müziği |yayını )?(?:durdur|duraklat|kapat)|müziği kes"#) != nil { return .stop }
        if match(#"(?:sonraki|başka|bir sonraki|diğer) (?:radyo(?:ya geç|yu aç| aç)?|kanal(?:a geç)?|istasyon(?:a geç)?)|radyoyu değiştir|başka (?:bir )?radyo aç"#) != nil { return .next }
        if match(#"(?:önceki|bir önceki) (?:radyo(?:ya dön|ya geç|yu aç)?|kanal(?:a dön)?|istasyon(?:a dön)?)"#) != nil { return .previous }
        if match(#"(?:bu radyoyu|radyoyu|bu kanalı|bu istasyonu) (?:favorilere ekle|favorilerime ekle|favori yap|kaydet)"#) != nil { return .favorite }
        if match(#"(?:bu radyoyu|radyoyu|bu kanalı) favori(?:lerden|lerimden) (?:çıkar|sil)"#) != nil { return .unfavorite }
        if match(#"favori radyo(?:mu|m|yu|larımı|larım)(?: aç| çal| neler| say)?|radyolarım(?: neler)?"#) != nil {
            return q.hasSuffix("aç") || q.hasSuffix("çal") ? .resume : .favorites
        }
        if match(#"hangi radyo(?: çalıyor| bu| açık)?|bu hangi radyo|radyoda (?:ne|hangi şarkı) (?:çalıyor|var)"#) != nil { return .playing }
        if active, match(#"(?:bu )?(?:ne|hangi şarkı) çalıyor|bu şarkı ne|bu ne"#) != nil { return .playing }
        if match(#"radyo(?:yu)?(?: aç| çal| başlat)|radyo"#) != nil { return .resume }
        // "haber kanalı aç", "bana bir haber kanalı aç", "haberleri dinleyelim": straight to the news, no question.
        if match(#"(?:bana )?(?:bir )?(?:haber(?:ler|leri|i)?|son dakika)(?: kanal(?:ı|ını|ları|larını))?(?: aç| açar mısın| çal| başlat| dinleyelim| dinlemek istiyorum)|haber kanalı"#) != nil {
            return .genre(RadioGenre.all[0].genre)
        }
        if let kind = match(#"(?:bana )?(?:bir )?(.+?) kanal(?:ı|ını|ları|larını)(?: aç| açar mısın| çal)"#)?.first, let genre = RadioGenre.named(kind) { return .genre(genre) }

        let open = #"(?: aç| açar mısın| çal| dinleyelim| dinlemek istiyorum| bul)"#
        let filler = #"(?: bir şey(?:ler)?| müzik| müziği| çalan bir şey)?"#
        for pattern in [#"radyo(?:da|dan)(?: bana)? (.+?)"# + filler + open, #"(.+?) radyo(?:su|sunu|yu|ları|larını)?"# + open, #"radyo (.+?)"# + open, #"(.+? fm)(?:'?[iıuü]|'?yi)?"# + open] {
            guard let name = match(pattern)?.first?.trimmingCharacters(in: .whitespaces), !name.isEmpty, name.count <= 50, name != "bir", name != "bana" else { continue }
            if let genre = RadioGenre.named(name.replacingOccurrences(of: #"^(?:bir |bana )+"#, with: "", options: .regularExpression)) { return .genre(genre) }
            return .station(name)
        }
        return nil
    }
}

/// The open directory radio-browser.info: read only, no key. Only what is searched for is sent.
public final class RadioDirectory {
    private let transport: HTTPTransport
    static let hosts = ["all.api.radio-browser.info", "de1.api.radio-browser.info"]

    public init(transport: HTTPTransport) { self.transport = transport }

    /// nil: the directory could not be reached.
    private func get(_ path: String, _ query: [String: String]) async -> [RadioStation]? {
        for host in Self.hosts {
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = host
            parts.path = "/json/" + path
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            guard let url = parts.url else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue("ATLAS/2.0", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await transport.send(request), response.statusCode == 200,
                  let list = try? JSONDecoder().decode(JSONValue.self, from: data).arrayValue else { continue }
            return list.compactMap(Self.station)
        }
        return nil
    }

    static func station(_ value: JSONValue) -> RadioStation? {
        func text(_ key: String) -> String { value[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let name = SpeechText.collapse(text("name").replacingOccurrences(of: "\n", with: " "))
        let address = text("url_resolved").isEmpty ? text("url") : text("url_resolved")
        let codec = text("codec").uppercased()
        guard !name.isEmpty, isPublic(address), !["OGG", "OPUS", "FLAC", "FLV"].contains(where: codec.contains), !codec.contains("WMA") else { return nil }
        return RadioStation(id: text("stationuuid"), name: String(name.prefix(60)), url: address, clicks: Int(value["clickcount"]?.doubleValue ?? 0))
    }

    /// Anybody can add an address to the directory, so nothing on this Mac or in the home network is opened.
    static func isPublic(_ address: String) -> Bool {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), host.contains("."), url.user == nil else { return false }
        if host.hasSuffix(".local") || host.hasPrefix("[") || host.contains(":") { return false }
        let numbers = host.split(separator: ".").compactMap { Int($0) }
        guard numbers.count == 4, host.split(separator: ".").count == 4 else { return true }
        switch (numbers[0], numbers[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168): return false
        case (172, 16...31): return false
        default: return true
        }
    }

    private static let common = ["order": "clickcount", "reverse": "true", "hidebroken": "true", "limit": "60"]

    /// A key for comparing names: "NTV Radyo", "ntv" and "N T V" are close.
    static func key(_ name: String) -> String {
        let plain = WakeWord.fold(name).folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US")).replacingOccurrences(of: "ı", with: "i")
        return plain.split { !$0.isLetter && !$0.isNumber }.filter { !["radyo", "radyosu", "radio", "fm", "canli", "turkiye", "istanbul"].contains($0) && !$0.allSatisfy(\.isNumber) }.joined()
    }

    /// Best match first; further entries are other streams of it or similar names.
    static func rank(_ list: [RadioStation], for name: String) -> [RadioStation] {
        let wanted = key(name)
        guard !wanted.isEmpty else { return [] }
        func score(_ s: RadioStation) -> Int {
            let k = key(s.name)
            if k == wanted { return 3 }
            if k.hasPrefix(wanted) { return 2 }
            return k.contains(wanted) ? 1 : 0
        }
        return unique(list).map { ($0, score($0)) }.filter { $0.1 > 0 }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.clicks > $1.0.clicks }.map(\.0)
    }

    static func unique(_ list: [RadioStation]) -> [RadioStation] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.url).inserted }
    }

    public func find(_ name: String) async -> [RadioStation]? {
        // The directory writes names with and without Turkish letters, so the plain form is asked too.
        let folded = WakeWord.fold(name)
        let plain = folded.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US")).replacingOccurrences(of: "ı", with: "i")
        func core(_ s: String) -> String {
            let left = s.split(separator: " ").filter { !["radyo", "radyosu", "fm"].contains($0) }.joined(separator: " ")
            return left.isEmpty ? s : left
        }
        var reached = false
        for country in ["TR", nil] {
            var all: [RadioStation] = []
            for text in Array(Set([core(folded), core(plain)])).sorted() {
                var query = Self.common
                query["name"] = text
                query["countrycode"] = country
                if let part = await get("stations/search", query) { reached = true; all += part }
            }
            let ranked = Self.rank(all, for: name)
            if !ranked.isEmpty { return Array(ranked.prefix(12)) }
        }
        return reached ? [] : nil
    }

    /// Most listened first, one entry per station.
    public func genre(_ genre: RadioGenre) async -> [RadioStation]? {
        var reached = false, all: [RadioStation] = []
        for (field, value) in [("tag", genre.tag), ("name", genre.title)] {
            var query = Self.common
            query[field] = value
            query["countrycode"] = "TR"
            if let part = await get("stations/search", query) { reached = true; all += part }
        }
        if all.isEmpty, !genre.local {
            var query = Self.common
            query["tag"] = genre.tag
            if let part = await get("stations/search", query) { reached = true; all = part }
        }
        return reached ? Self.oneEach(all) : nil
    }

    public func popular() async -> [RadioStation]? {
        var query = Self.common
        query["countrycode"] = "TR"
        return await get("stations/search", query).map(Self.oneEach)
    }

    static func oneEach(_ list: [RadioStation]) -> [RadioStation] {
        var seen = Set<String>()
        return Array(unique(list).sorted { $0.clicks > $1.clicks }.filter { seen.insert(key($0.name)).inserted }.prefix(25))
    }

    /// The directory asks players to report a start; it keeps the "most listened" order useful.
    public func played(_ station: RadioStation) async {
        guard UUID(uuidString: station.id) != nil else { return }
        _ = await get("url/" + station.id, [:])
    }
}

public final class RadioShelf {
    private let defaults: UserDefaults
    public init(defaults: UserDefaults) { self.defaults = defaults }

    private func read(_ key: String) -> [RadioStation] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([RadioStation].self, from: $0) } ?? []
    }
    private func write(_ list: [RadioStation], _ key: String) { if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) } }

    public var favorites: [RadioStation] { read("radio.favorites") }
    public var last: RadioStation? {
        get { read("radio.last").first }
        set { write(newValue.map { [$0] } ?? [], "radio.last") }
    }

    /// The station of this kind heard last, so "haber kanalı aç" goes on with the user's own channel.
    public func remember(_ station: RadioStation, for genre: RadioGenre) { write([station], "radio.genre." + genre.tag) }

    /// The remembered station first, then the others.
    public func order(_ list: [RadioStation], for genre: RadioGenre) -> [RadioStation] {
        guard let own = read("radio.genre." + genre.tag).first else { return list }
        return [own] + list.filter { $0.url != own.url }
    }

    public func add(_ station: RadioStation) -> String {
        guard !favorites.contains(where: { $0.url == station.url }) else { return "\(station.name) zaten favorilerinde." }
        guard favorites.count < 30 else { return "En fazla 30 favori radyo olabilir." }
        write(favorites + [station], "radio.favorites")
        return "\(station.name) favorilerine eklendi."
    }

    public func remove(_ station: RadioStation) -> String {
        guard favorites.contains(where: { $0.url == station.url }) else { return "\(station.name) favorilerinde değil." }
        write(favorites.filter { $0.url != station.url }, "radio.favorites")
        return "\(station.name) favorilerinden çıkarıldı."
    }
}

extension RadioCommand {
    public static var newsGenre: RadioGenre { RadioGenre.all[0].genre }

    /// From the model's tool call.
    public static func tool(_ input: JSONValue) -> RadioCommand? {
        let name = ToolArgs.string(input, "ad")
        switch ToolArgs.string(input, "islem") {
        case "cal":
            guard let name else { return .resume }
            return RadioGenre.named(name).map { .genre($0) } ?? .station(name)
        case "kapat": return .stop
        case "sonraki": return .next
        case "onceki": return .previous
        case "calan": return .playing
        case "favori_ekle": return .favorite
        case "favoriler": return .favorites
        default: return nil
        }
    }
}

public enum WakeNames {
    /// The same station under slightly different spellings.
    public static func same(_ a: String, _ b: String) -> Bool {
        let x = RadioDirectory.key(a), y = RadioDirectory.key(b)
        return !x.isEmpty && x == y
    }
}
