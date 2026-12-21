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

    /// A sentence may be said before the reply is finished only if the final check would keep it as is.
    public static func streamable(_ sentence: String, request: String, actions: [String]) -> Bool {
        checked(sentence, request: request, actions: actions, links: []) == sentence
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
    /// Off: no memory records are sent to the model. Records stay on the Mac until the user deletes them.
    public var memoryEnabled: Bool {
        get { defaults.object(forKey:"atlas.memoryEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey:"atlas.memoryEnabled") }
    }
    public var memoryMigrated: Bool {
        get { defaults.bool(forKey:"atlas.memoryMigrated") }
        set { defaults.set(newValue, forKey:"atlas.memoryMigrated") }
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
        case "müzik aç","müziği aç","müzik açar mısın","bana müzik açar mısın","benim müzik açar mısın","bana bir müzik açar mısın","müziği devam ettir": return "cal"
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

extension M6 {
    public static func musicSearch(_ query: String) -> URL? {
        guard !query.isEmpty, query.count <= 200, query.rangeOfCharacter(from: .controlCharacters) == nil, let term = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "music://music.apple.com/search?term=" + term)
    }

    static func wantsVideo(_ request: String) -> Bool {
        let q = WakeWord.fold(request)
        return ["youtube","you tube","brave","video","klip","tarayıcı","web'de"].contains(where: q.contains)
    }

    public static func cleanSong(_ query: String) -> String {
        let s = query.replacingOccurrences(of: #"(?i)(?<=\p{L})['’](?:den|dan|ten|tan|in|ın|ün|un)(?=\s)"#, with:"", options:.regularExpression)
        return SpeechText.collapse(s)
    }

    static func unfinishedArtist(_ input: String) -> String? {
        var s = input
        if case .command(let rest) = WakeWord.parse(s) { s = rest }
        guard s.hasSuffix("...") || s.hasSuffix("…"),
              let prefix = s.range(of:#"(?i)^(?:bana\s+)?(?:apple music|apple müzik|müzik uygulaması)\s+üzerinden(?:\s|[.…])+"#,options:.regularExpression) else { return nil }
        let name = String(s[prefix.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return !name.isEmpty && name.count <= 60 && name.split(separator:" ").count <= 3 ? name : nil
    }

    static func continuedSong(artist: String, reply: String) -> String? {
        let title = reply.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let q = WakeWord.fold(title)
        guard !title.isEmpty, title.count <= 65, !reply.contains("?"), !wantsVideo(reply),
              WakeWord.parse(reply) == .none, !WakeWord.isEnd(reply),
              !tracksMatch(artist, title), !tracksMatch(title, artist),
              title.split(separator:" ").count <= 5,
              title.range(of:#"^[\p{L}\p{M}\p{N} '’&-]+$"#,options:.regularExpression) != nil,
              !["boş ver","sağ ol","bir dakika","bir saniye","nasılsın","bilmiyorum","istemiyorum","yok","evet","hayır","tamam","yeniden","tekrar"].contains(q),
              Set(q.split(separator:" ")).isDisjoint(with:["iptal","vazgeç","vazgeçtim","dur","durdur","bekle","kapat","sus","aç","çal","hayır","mikrofon","hava","saat","neden","teşekkür","arama","kalsın","atlas"])
        else { return nil }
        return cleanSong(artist + " " + title)
    }

    static func directSong(_ request: String) -> String? {
        var raw = request
        if case .command(let rest) = WakeWord.parse(raw) { raw = rest }
        raw = SpeechText.collapse(raw.replacingOccurrences(of:#"(?:\.{3,}|…)"#,with:" ",options:.regularExpression))
        let stripped = raw.replacingOccurrences(of: #"(?i)^(?:bana )?(?:müzik uygulaması|apple music|apple müzik) (?:üzerinden|üzerinde|ile)\s+"#,with:"",options:.regularExpression)
        let explicit = stripped != raw
        raw = stripped
        let q = WakeWord.fold(raw)
        guard !wantsVideo(raw), q.count < 160, !raw.contains("\n"),
              !["playlist","liste","arşiv","spotify","uygulama","dosya","şarkı sözü","çalma","kitap","alarm","tarif","film","kütüphane","http"," sonra "," ve "," ama "].contains(where: q.contains)
        else { return nil }
        guard let suffix = raw.range(of: #"(?i)\s+(?:çal|aç|çalar mısın|açar mısın|çalabilir misin|açabilir misin)[.!?,…\s]*$"#, options:.regularExpression) else {
            guard explicit, !raw.contains("?"), !q.isEmpty, !q.contains(" nasıl"), !q.contains("mısın") else { return nil }
            return cleanSong(raw.trimmingCharacters(in:.punctuationCharacters))
        }
        var song = String(raw[..<suffix.lowerBound])
        let artist = song.range(of: #"(?i)['’](?:den|dan|ten|tan)\s"#,options:.regularExpression) != nil
        let marked = WakeWord.fold(song).hasSuffix(" şarkısını")
        guard marked || artist || explicit || WakeWord.fold(song).hasSuffix(" song") || WakeWord.fold(String(raw[suffix])).hasPrefix("çal") else { return nil }
        song = song.replacingOccurrences(of: #"(?i)^(?:bana |lütfen )+| şarkısını$"#,with:"",options:.regularExpression)
        let name = cleanSong(song)
        guard !["","müzik","müziği","bir müzik","şarkı","bir şarkı","bir şey","şunu","onu","bunu","tekrar","devam","baştan","sıradaki","rastgele"].contains(WakeWord.fold(name)) else { return nil }
        return name
    }
}

public struct TemporaryMusicVolume {
    public let original: Int
    public let lowered: Int
    public init?(original: Int) {
        guard (2...100).contains(original) else { return nil }
        self.original = original
        lowered = max(1, original / 5)
    }
    public func restore(current: Int) -> Int? { current == lowered ? original : nil }
}

extension M6 {
    /// Stop/resume phrases that should reach whatever is playing (here: the YouTube video).
    public static func videoControl(_ input: String) -> String? {
        var command = input
        if case .command(let rest) = WakeWord.parse(input) { command = rest }
        switch WakeWord.fold(command) {
        case "durdur", "duraklat", "sustur", "dur", "şarkıyı durdur", "müziği durdur", "müziği kapat", "şarkıyı duraklat",
             "videoyu durdur", "videoyu duraklat", "durdurur musun", "durdurabilir misin":
            return "duraklat"
        case "devam et", "devam", "devam ettir", "videoya devam et", "videoyu devam ettir", "müziği devam ettir", "şarkıya devam et":
            return "devam"
        default:
            return nil
        }
    }

    /// The user asked for Brave or YouTube in the last few turns, and did not switch to Apple Music now.
    public static func prefersBrowserPlayback(_ userTexts: [String]) -> Bool {
        guard let last = userTexts.last else { return false }
        let now = WakeWord.fold(last)
        if ["apple music", "apple müzik", "müzik uygulaması", "müzik uygulamasından"].contains(where: now.contains) { return false }
        return userTexts.contains { text in
            let q = WakeWord.fold(text)
            return q.contains("brave") || q.contains("youtube") || q.contains("you tube")
        }
    }
}

/// Lets the conversation route stop/resume to a playing YouTube video.
@MainActor
public protocol MediaState: AnyObject {
    var videoActive: Bool { get }
}

