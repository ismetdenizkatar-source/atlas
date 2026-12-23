import Foundation

/// A page of rows for the AirDeck list and the row that is marked.
public struct DeckList: Equatable {
    public static let visible = 7
    public let title: String
    public let rows: [String]
    public private(set) var index = 0
    public init(title: String, rows: [String]) { self.title = title; self.rows = rows }

    public mutating func move(_ step: Int) { index = min(max(0, index + step), max(0, rows.count - 1)) }

    /// Rows on screen: the marked one stays in the middle until an end of the list is reached.
    public var window: Range<Int> {
        let first = min(max(0, index - Self.visible / 2), max(0, rows.count - Self.visible))
        return first..<min(rows.count, first + Self.visible)
    }
}

extension M6 {
    /// Other ways to read a song name that was not found: without a Turkish case ending ("Pompalamasyonu" → "Pompalamasyon"),
    /// and with a first letter that is easily misheard ("Bombalamasyon"). `sure` is false for a guess that must be asked about.
    public static func songVariants(_ query: String) -> [(query: String, sure: Bool)] {
        var words = query.split(separator: " ").map(String.init)
        guard let last = words.last else { return [] }
        var out: [(String, Bool)] = []
        var stem: String?
        if let range = last.range(of: #"(?i)(?:['’](?:[yn]?[ıiuü]|n[ıiuü]n|[ıiuü]n)|(?<=\p{L}{5})[yn]?[ıiuü])$"#, options: .regularExpression) {
            words[words.count - 1] = String(last[..<range.lowerBound])
            stem = words.joined(separator: " ")
            out.append((stem!, true))
        }
        let base = stem ?? query
        let swaps: [Character: String] = ["b": "p", "p": "b", "d": "t", "t": "d", "g": "k", "k": "g", "c": "ç", "ç": "c", "v": "f", "f": "v"]
        if base.count >= 6, !base.contains(" "), let first = base.lowercased(with: Locale(identifier: "tr_TR")).first, let other = swaps[first] {
            out.append((other + base.dropFirst(), false))
        }
        return out
    }
}
