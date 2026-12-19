import Foundation

public enum M6 {
    public static func webURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https", let host = url.host,
              host.contains("."), url.user == nil, url.password == nil, url.port == nil,
              host.range(of: #"^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$"#, options: .regularExpression) != nil,
              !host.hasSuffix(".local") else { return nil }
        return url
    }

    public static func playlist(_ name: String) -> String {
        let key = WakeWord.fold(name)
        let icons = ["taç":"👑","touch":"👑","ay":"🌙","hilal":"🌙","şimşek":"⚡️","yıldırım":"⚡️",
                     "suşi":"🍣","yaprak":"🍃","fare":"🐁","kas":"💪","rusya":"🇷🇺"]
        return icons.first { key == $0.key || key.hasPrefix($0.key + " emoji") }?.value ?? name
    }

    public static func tracksMatch(_ query: String, _ track: String) -> Bool {
        func normalize(_ s: String) -> String {
            s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier:"en_US"))
             .lowercased().filter { $0.isLetter || $0.isNumber }
             .replacingOccurrences(of:"judgement", with:"judgment")
        }
        let words = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { normalize(String($0)) }
        let actual = normalize(track)
        return !words.isEmpty && words.allSatisfy { actual.contains($0) }
    }

    public static func sources(_ blocks: [JSONValue]) -> [String] {
        var links = [String]()
        for block in blocks {
            let rows = block["type"]?.stringValue == "web_search_tool_result" ?
                block["content"]?.arrayValue : block["citations"]?.arrayValue
            for row in rows ?? [] {
                if let url = row["url"]?.stringValue, webURL(url) != nil, !links.contains(url) {
                    links.append(url)
                }
            }
        }
        return links
    }

    public static func checked(_ reply: String, request: String, actions: [String], links: [String]) -> String {
        let q = WakeWord.fold(request)
        let s = WakeWord.fold(reply)
        if reply.contains("[İşlem:") || reply.contains("[İŞLEM") {
            return "Bu işlem için doğrulanmış bir sonuç yok."
        }
        if links.isEmpty && (["kaynaklara göre","kaynaklar birbiri","web'de buldum","araştırdım","internette buldum"].contains(where:s.contains)
          || (["hava","sıcaklık","güncel fiyat","son dakika","bugünkü kur"].contains(where:q.contains)
          && !s.contains("doğrulayam") && (!reply.contains("?") || reply.contains(where: \.isNumber)))) {
            return "Güncel bir kaynak doğrulayamadım."
        }
        if actions.isEmpty && ["durdurdum","duraklattım","başlattım","çaldım","açtım","kapattım","gönderdim","kaydettim","sildim","çalıyorum","çalıyor","tıkladım"].contains(where:s.contains) {
            return "İşlemin gerçekleştiğini doğrulayamadım."
        }
        return reply
    }
}

/// Optional context belongs to the Mac instance, never to the shared test client.
@MainActor
public protocol SessionContext: AnyObject {
    var context: String { get }
    func beginTurn()
    func endTurn()
}

public final class Preferences {
    private let defaults: UserDefaults
    public init(_ defaults: UserDefaults) { self.defaults = defaults }
    public var notes: String {
        get { defaults.string(forKey:"atlas.memory") ?? "" }
        set { defaults.set(String(newValue.prefix(4000)), forKey:"atlas.memory") }
    }
    public var learnMusic: Bool {
        get { defaults.bool(forKey:"atlas.musicLearn") }
        set { defaults.set(newValue, forKey:"atlas.musicLearn"); if !newValue { clearMusic() } }
    }
    public var favorites: [String] { defaults.stringArray(forKey:"atlas.tracks") ?? [] }
    public func record(_ name: String, skip: Bool = false) {
        guard learnMusic, !name.isEmpty else { return }
        var tracks = favorites.filter { $0 != name }
        if !skip { tracks.insert(name, at:0) }
        defaults.set(Array(tracks.prefix(16)), forKey:"atlas.tracks")
    }
    public func clearMusic() { defaults.removeObject(forKey:"atlas.tracks") }
}

extension M6 {
    static func singlePlayback(_ input: String) -> Bool {
        let words = WakeWord.fold(input).split(separator: " ").map(String.init)
        guard words.count <= 10, !words.contains(where: { ["ve","sonra","ardından","ama","ayrıca","açıp","çalıp"].contains($0) }) else { return false }
        let command = words.joined(separator: " ")
        return [" çal"," aç"," çalar mısın"," açar mısın"," başlat"," durdur"].contains { command.hasSuffix($0) }
    }

    public static func mediaCommand(_ input: String, recent: Bool) -> String? {
        var command = input
        if case .command(let rest) = WakeWord.parse(input) { command = rest }
        switch WakeWord.fold(command) {
        case "müzik aç","müziği aç","müzik açar mısın","bana müzik açar mısın","benim müzik açar mısın","müziği devam ettir": return "cal"
        case "müziği durdur","şarkıyı durdur","müzik kapat","müziği kapat","şarkıyı duraklat": return "duraklat"
        case "durdur","duraklat": return recent ? "duraklat" : nil
        case "devam et","devam","devam ettir": return recent ? "cal" : nil
        case "şarkıyı baştan başlat","şarkı baştan başlat": return "bastan"
        case "baştan başlat": return recent ? "bastan" : nil
        default: return nil
        }
    }
}

extension M6 {
    public static func videoCommand(_ input: String) -> String? {
        var command = input
        if case .command(let rest) = WakeWord.parse(input) { command = rest }
        let phrase = WakeWord.fold(command)
        switch phrase {
        case "videoyu oynat", "videoyu aç", "videoyu başlat", "videoyu başlatabilirsin",
             "videoyu başlatabilirsin bu arada", "videoyu başlatır mısın", "videoya devam et",
             "videoyu devam ettir", "ilk videoyu oynat", "ilk videoyu aç": return "oynat"
        case "videoyu durdur", "videoyu duraklat": return "duraklat"
        default: return nil
        }
    }

    public enum YouTubePage: Equatable {
        case results(String), video(String)
    }

    public static func youtubePage(_ raw: String) -> YouTubePage? {
        guard let url = webURL(raw), ["www.youtube.com","youtube.com","m.youtube.com"].contains(url.host ?? ""),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let key = url.path == "/results" ? "search_query" : "v"
        guard let encoded = comps.percentEncodedQueryItems?.first(where: { $0.name == key })?.value,
              let value = encoded.replacingOccurrences(of:"+", with:" ").removingPercentEncoding,
              !value.isEmpty else { return nil }
        if url.path == "/results" { return .results(value) }
        if url.path == "/watch", validVideoID(value) { return .video(value) }
        return nil
    }

    public static func validVideoID(_ id: String) -> Bool {
        id.utf8.count == 11 && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }
}
