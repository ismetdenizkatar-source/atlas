import Foundation

/// A page of rows for the AirDeck list and the row that is marked.
public struct DeckList: Equatable {
    public static let visible = 7
    public let title: String
    public let rows: [String]
    public private(set) var index = 0
    private struct Step: Equatable { let at: Double, from: Int }
    private var trail: [Step] = []
    public init(title: String, rows: [String]) { self.title = title; self.rows = rows }

    public mutating func move(_ step: Int, at time: Double = 0) {
        let next = min(max(0, index + step), max(0, rows.count - 1))
        guard next != index else { return }
        trail = trail.suffix(19) + [Step(at: time, from: index)]
        index = next
    }

    /// Back to the row that was marked at `time`: closing the hand must not carry the list one row on.
    public mutating func rewind(to time: Double) {
        if let first = trail.first(where: { $0.at > time }) { index = first.from }
        trail = []
    }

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
        func add(_ pattern: String) {
            guard let range = last.range(of: pattern, options: .regularExpression) else { return }
            words[words.count - 1] = String(last[..<range.lowerBound])
            let text = words.joined(separator: " ")
            if stem == nil { stem = text }
            out.append((text, true))
        }
        if last.contains(where: { "'’".contains($0) }) {
            add(#"(?i)['’](?:[yn]?[ıiuü]n?)$"#)
        } else {
            // "syonu" can be "syon-u" or "syo-nu": try the shorter ending first.
            add(#"(?i)(?<=\p{L}{5})[ıiuü]$"#)
            add(#"(?i)(?<=\p{L}{4}[aeıioöuü])[yn][ıiuü]$"#)
        }
        let base = stem ?? query
        let swaps: [Character: String] = ["b": "p", "p": "b", "d": "t", "t": "d", "g": "k", "k": "g", "c": "ç", "ç": "c", "v": "f", "f": "v"]
        if base.count >= 6, !base.contains(" "), let first = base.lowercased(with: Locale(identifier: "tr_TR")).first, let other = swaps[first] {
            out.append((other + base.dropFirst(), false))
        }
        return out
    }
}
