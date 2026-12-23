import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct SongOption: Equatable, Sendable {
    public let title: String
    public let artist: String
    public var query: String { artist + " " + title }
    public init(title: String, artist: String) { self.title = title; self.artist = artist }

    static func selected(_ reply: String, from options: [SongOption]) -> String? {
        var input = reply
        if case .command(let rest) = WakeWord.parse(reply) { input = rest }
        input = input.replacingOccurrences(of:#"(?i)\s+(?:çal|aç|çalar mısın|açar mısın)[.!?,…\s]*$"#, with:"",options:.regularExpression)
        let q = WakeWord.fold(input)
        if options.count == 1, ["evet","evet çal","çal","olur"].contains(q) { return options.first?.query }
        let ordinals = [["1","bir","birinci","birincisi","ilki","ilkini","birincisini","birinciyi"],
                        ["2","iki","ikinci","ikincisi","ikincisini","ikinciyi"],
                        ["3","üç","üçüncü","üçüncüsü","üçüncüsünü","üçüncüyü"]]
        if let i = ordinals.firstIndex(where: { $0.contains(q) }), options.indices.contains(i) {
            return options[i].query
        }
        let key = SongMatcher.key(q.replacingOccurrences(of:#"['’](?:i|ı|u|ü|yi|yı|yu|yü)$"#,with:"",options:.regularExpression))
        guard !key.isEmpty else { return nil }
        let matches = options.filter { song in
            [song.artist, song.title, song.query, song.title + " " + song.artist].contains { SongMatcher.key($0) == key }
        }
        return matches.count == 1 ? matches[0].query : nil
    }
}

extension M6 {
    public enum CatalogResult: Equatable, Sendable {
        case track(String, String, URL), choices([SongOption]), missing, unknown
    }

    public static func catalogResult(_ data: Data, status: Int, query: String) -> CatalogResult {
        guard let page = SongPage(data, status) else { return .unknown }
        return SongMatcher(query).rank(page).result
    }

    /// Start with the complete request. A misheard name may hide the right
    /// recording entirely, so search two smaller terms only on a weak result.
    public static func resolveSong(_ query: String,
        lookup: (@Sendable (Int64, String) async -> (Data, Int)?)? = nil,
        fetch: @escaping @Sendable (String) async -> (Data, Int)?) async -> CatalogResult {
        guard !Task.isCancelled, musicSearch(query) != nil,
              let (data, status) = await fetch(query), !Task.isCancelled,
              var page = SongPage(data, status) else { return .unknown }
        let matcher = SongMatcher(query)
        let first = matcher.rank(page)
        let terms = matcher.retryTerms
        if first.exact || terms.isEmpty { return first.result }
        await withTaskGroup(of: SongPage?.self) { group in
            for term in terms {
                group.addTask {
                    guard !Task.isCancelled, let (bytes, code) = await fetch(term) else { return nil }
                    return SongPage(bytes, code,limit:200)
                }
            }
            for await extra in group {
                guard let extra else { page.incomplete = true; continue }
                page.rows += extra.rows
                page.incomplete = page.incomplete || extra.incomplete
            }
        }
        guard !Task.isCancelled else { return .unknown }
        let ranked = matcher.rank(page)
        guard !ranked.exact, let lookup, let artistID = matcher.artistID(in:page) else { return ranked.result }
        // Apple can omit the right recording from text search. Resolve the
        // exact artist's catalog and then a matching single, if available.
        guard let (bytes, code) = await lookup(artistID,"song"), !Task.isCancelled,
              let catalog = SongPage(bytes,code,limit:201) else { return .unknown }
        page.rows += catalog.rows
        page.incomplete = page.incomplete || catalog.incomplete
        let artistMatch = matcher.rank(page)
        if artistMatch.exact { return artistMatch.result }
        guard !Task.isCancelled, let (albums,status) = await lookup(artistID,"album"), status == 200,
              let root = try? JSONDecoder().decode(JSONValue.self,from:albums),
              let releases = root["results"]?.arrayValue, releases.count <= 201,
              root["resultCount"]?.doubleValue == Double(releases.count) else { return .unknown }
        for album in releases {
            guard let id = album["collectionId"]?.doubleValue, id > 0, id < 1e15, id.rounded() == id,
                  let name = album["collectionName"]?.stringValue,
                  let by = album["artistName"]?.stringValue,
                  album["artistId"]?.doubleValue == Double(artistID) else { continue }
            let title = name.replacingOccurrences(of:#"(?i)\s+-\s+(?:single|ep)$"#,with:"",options:.regularExpression)
            let a = SongMatcher.key(by), t = SongMatcher.key(title)
            guard matcher.whole == a+t || matcher.whole == t+a else { continue }
            guard !Task.isCancelled, let (data,status) = await lookup(Int64(id),"song"),
                  let release = SongPage(data,status,limit:201) else { return .unknown }
            page.rows += release.rows
            let found = matcher.rank(page)
            return found.exact ? found.result : .unknown
        }
        return artistMatch.result
    }

    public static func appleCatalog(_ query: String) async -> CatalogResult {
        await resolveSong(query,lookup: { id, entity in
            guard let url = URL(string:"https://itunes.apple.com/lookup?id=\(id)&country=TR&entity=\(entity)&limit=200") else { return nil }
            return await appleData(url)
        }, fetch: { term in
            guard let url = catalogURL(term:term,expanded:term != query) else { return nil }
            return await appleData(url)
        })
    }

    private static func appleData(_ url: URL) async -> (Data,Int)? {
        guard !Task.isCancelled,
              let (data,response) = try? await URLSession.shared.data(for:URLRequest(url:url,timeoutInterval:5)),
              let http = response as? HTTPURLResponse else { return nil }
        return (data,http.statusCode)
    }

    public static func catalogURL(term: String, expanded: Bool) -> URL? {
        guard musicSearch(term) != nil else { return nil }
        var parts = URLComponents(string:"https://itunes.apple.com/search")!
        parts.queryItems = [
            URLQueryItem(name:"term",value:term), URLQueryItem(name:"country",value:"TR"),
            URLQueryItem(name:"media",value:"music"),
            URLQueryItem(name:"entity",value:expanded ? "musicTrack" : "song"),
            URLQueryItem(name:"limit",value:expanded ? "200" : "50")
        ]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        return parts.url
    }

    // Compare the actual playing track, never a fuzzy match or substring.
    public static func playingMatches(title: String, artist: String, reported: String) -> Bool {
        let parts = reported.components(separatedBy: " — ")
        guard parts.count == 2, !title.isEmpty, !artist.isEmpty else { return false }
        return SongMatcher.key(title) == SongMatcher.key(parts[0]) &&
               SongMatcher.key(artist) == SongMatcher.key(parts[1])
    }
}

private struct SongPage: Sendable {
    struct Row: Sendable {
        let song: SongOption
        let native: URL?
        let artistID: Int64?
    }
    var rows: [Row] = []
    var incomplete = false
    let capped: Bool

    init?(_ data: Data, _ status: Int, limit: Int = 50) {
        guard status == 200, let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              let hits = root["results"]?.arrayValue, hits.count <= limit,
              root["resultCount"]?.doubleValue == Double(hits.count) else { return nil }
        capped = hits.count == limit
        for hit in hits {
            if ["artist","collection"].contains(hit["wrapperType"]?.stringValue ?? "") { continue }
            if let kind = hit["kind"]?.stringValue, kind != "song" { continue }
            guard let title = hit["trackName"]?.stringValue, let artist = hit["artistName"]?.stringValue,
                  !title.isEmpty, !artist.isEmpty, (title + artist).count <= 300,
                  (title + artist).rangeOfCharacter(from:.controlCharacters) == nil else {
                incomplete = true
                continue
            }
            var native: URL?
            if let link = hit["trackViewUrl"]?.stringValue, let url = M6.webURL(link),
               ["music.apple.com","itunes.apple.com"].contains(url.host ?? ""),
               let id = hit["trackId"]?.doubleValue, id > 0, id < 1e15, id.rounded() == id {
                native = URL(string:"music://music.apple.com/tr/song/\(Int64(id))?app=music&play=1")
            }
            var artistID: Int64?
            if let id = hit["artistId"]?.doubleValue, id > 0, id < 1e15, id.rounded() == id { artistID = Int64(id) }
            rows.append(Row(song: SongOption(title:title,artist:artist), native:native,artistID:artistID))
        }
    }
}

struct SongMatcher {
    let words: [String]
    let whole: String
    let splits: [(String,String)]

    init(_ query: String) {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        words = tokens
        let pieces = tokens.map(Self.key).filter { !$0.isEmpty }
        whole = pieces.joined()
        splits = pieces.indices.dropFirst().prefix(14).map { i in
            (pieces.prefix(i).joined(), pieces.dropFirst(i).joined())
        }
    }

    static func key(_ text: String) -> String {
        text.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US"))
            .lowercased().replacingOccurrences(of:"ı", with:"i").filter { $0.isLetter || $0.isNumber }
    }

    var retryTerms: [String] {
        guard words.count >= 2, words.count <= 15 else { return [] }
        // Long words near opposite ends are more selective than a connector.
        let cut = (words.count + 1) / 2
        var terms: [String] = []
        for half in [words.prefix(cut), words.dropFirst(cut)] {
            guard let word = half.max(by: { $0.count < $1.count }),
                  Self.key(word).count >= 3, !terms.contains(word) else { continue }
            terms.append(word)
        }
        return terms
    }

    private static func sounds(_ text: String) -> String {
        var result = text
        for (from,to) in [("ph","f"),("ck","k"),("sh","s"),("ch","c"),("ee","i"),
                          ("ea","e"),("io","yo"),("cr","kr"),("iy","i"),("w","v"),("q","k"),("z","s")] {
            result = result.replacingOccurrences(of:from, with:to)
        }
        return result
    }

    // Bounded spelling distance including adjacent swapped letters. Never
    // autocorrect a very short name or accept a different number in a title.
    static func close(_ a: String, _ b: String, correction: Bool = false) -> Bool {
        let size = min(a.count,b.count)
        guard size >= 4, max(a.count,b.count) <= 64, abs(a.count-b.count) <= 3,
              a.filter(\.isNumber) == b.filter(\.isNumber) else { return false }
        let x = Array(sounds(a)), y = Array(sounds(b))
        let limit = correction && size >= 7 ? 3 : (size >= 8 ? 2 : 1)
        guard abs(x.count-y.count) <= limit else { return false }
        var prev = Array(0...y.count), older = prev
        for i in x.indices {
            var row = [i + 1]
            for j in y.indices {
                var d = min(prev[j] + (x[i] == y[j] ? 0 : 1), row[j]+1, prev[j+1]+1)
                if i > 0, j > 0, x[i] == y[j-1], x[i-1] == y[j] { d = min(d,older[j-1]+1) }
                row.append(d)
            }
            if row.min()! > limit { return false }
            older = prev
            prev = row
        }
        return prev[y.count] <= limit
    }

    private enum Confidence: Int {
        case none, similarTitle, uncertainPair, artistOnly, version, corrected, title, exact
    }

    private func confidence(_ song: SongOption) -> Confidence {
        let title = Self.key(song.title), artist = Self.key(song.artist)
        guard !whole.isEmpty, !title.isEmpty, !artist.isEmpty else { return .none }
        if whole == title + artist || whole == artist + title { return .exact }
        if whole == title { return .title }
        if whole == artist { return .artistOnly }
        // Keep alternate versions available, but never silently replace
        // a studio recording with a live, remixed or remastered version.
        if let i = song.title.firstIndex(where: { $0 == "(" || $0 == "[" }) {
            let base = Self.key(String(song.title[..<i]))
            if !base.isEmpty, whole == base || whole == base + artist || whole == artist + base {
                return .version
            }
        }
        var uncertain = false
        for (left,right) in splits {
            for (a,t) in [(left,right),(right,left)] {
                if t == title && Self.close(a,artist) { return .corrected }
                if a == artist && Self.close(t,title) { return .corrected }
                if a == artist && t.prefix(2) == title.prefix(2) && Self.close(t,title,correction:true) { uncertain = true }
                if Self.close(a,artist) && Self.close(t,title) { uncertain = true }
            }
        }
        if uncertain { return .uncertainPair }
        if Self.close(whole,title) { return .similarTitle }
        return .none
    }

    fileprivate func artistID(in page: SongPage) -> Int64? {
        let parts = Set(splits.flatMap { [$0.0,$0.1] })
        var best = 0
        var counts: [Int64:Int] = [:]
        for row in page.rows {
            guard let id = row.artistID else { continue }
            let name = Self.key(row.song.artist)
            guard name.count >= 3, name.count >= best, parts.contains(name) else { continue }
            if name.count > best { counts.removeAll(); best = name.count }
            counts[id,default:0] += 1
        }
        return counts.max { $0.value < $1.value }?.key
    }

    fileprivate func rank(_ page: SongPage) -> (result: M6.CatalogResult, exact: Bool) {
        var best = Confidence.none
        var matches: [String:SongPage.Row] = [:]
        var order: [String] = []
        for row in page.rows {
            let level = confidence(row.song)
            guard level != .none, level.rawValue >= best.rawValue else { continue }
            if level.rawValue > best.rawValue { matches.removeAll(); order.removeAll(); best = level }
            let key = Self.key(row.song.artist) + "|" + Self.key(row.song.title)
            if matches[key] == nil { order.append(key) }
            if matches[key]?.native == nil { matches[key] = row }
        }
        let exact = best == .exact || best == .title || best == .artistOnly
        guard !matches.isEmpty else { return (page.incomplete || page.capped ? .unknown : .missing, false) }
        guard matches.values.allSatisfy({ $0.native != nil }) else { return (.unknown, true) }
        if matches.count > 1 || best.rawValue < Confidence.corrected.rawValue || (page.incomplete && !exact) {
            let songs = order.compactMap { matches[$0]?.song }
            return (.choices(songs),exact)
        }
        guard let row = matches.values.first, let url = row.native else { return (.unknown,true) }
        return (.track(row.song.title,row.song.artist,url),exact)
    }
}
