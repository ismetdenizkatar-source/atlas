import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Turns a written reply into something pleasant to hear, and cuts it into speakable pieces.
public enum SpeechText {
    public static func forSpeech(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"https?://\S+"#, with: "bağlantı", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^[ \t]*(?:[-•*+]|\d+[.)])[ \t]+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[*_#`>|]"#, with: "", options: .regularExpression)
        s = String(String.UnicodeScalarView(s.unicodeScalars.filter { !isEmoji($0) }))

        let lines = s.components(separatedBy: .newlines)
            .map { collapse($0) }
            .filter { !$0.isEmpty }
        let joined = lines.enumerated().map { index, line in
            let last = index == lines.count - 1
            if last || line.last.map({ ".!?…:;".contains($0) }) == true { return line }
            return line + "."
        }.joined(separator: " ")
        return collapse(joined)
    }

    /// About a minute of speech. Longer answers are read up to a sentence boundary, then point to the screen.
    public static let spokenBudget = 700
    public static let moreOnScreen = "Devamı ekranda."

    /// Keep the original answer in chat. Only shorten the audio, and never mid-sentence.
    public static func spokenReply(_ reply: String, request: String, mode: VoiceMode = .balanced) -> String {
        guard mode.speaks else { return "" }
        let budget = mode.spokenBudget
        let text = forSpeech(reply)
        if wantsDetail(request) { return text }
        var spoken = ""
        var words: [Substring] = []
        for word in text.split(separator: " ") {
            words.append(word)
            guard let last = word.last, ".!?…".contains(last) else { continue }
            let sentence = words.joined(separator: " ")
            words = []
            if spoken.isEmpty { spoken = sentence; continue }
            guard spoken.count + 1 + sentence.count <= budget else { return spoken + " " + moreOnScreen }
            spoken += " " + sentence
        }
        guard !words.isEmpty else { return spoken }
        let tail = words.joined(separator: " ")
        if spoken.isEmpty { return tail }
        return spoken.count + 1 + tail.count <= budget ? spoken + " " + tail : spoken + " " + moreOnScreen
    }

    /// What `spokenReply` left out, so "Devamını oku" can read it. Empty when everything was spoken.
    public static func unspoken(_ reply: String, mode: VoiceMode = .balanced) -> String {
        let spoken = spokenReply(reply, request: "", mode: mode)
        guard spoken.hasSuffix(moreOnScreen) else { return mode.speaks ? "" : forSpeech(reply) }
        let head = String(spoken.dropLast(moreOnScreen.count)).trimmingCharacters(in: .whitespaces)
        let full = forSpeech(reply)
        guard full.hasPrefix(head) else { return full }
        return String(full.dropFirst(head.count)).trimmingCharacters(in: .whitespaces)
    }

    static let englishWords: Set<String> = ["the", "and", "of", "to", "in", "were", "was", "is", "are", "on", "at", "by",
        "with", "who", "that", "have", "has", "been", "when", "expected", "people", "killed", "including", "from", "for", "after"]

    /// Removes sentences copied in English from sources; ATLAS answers in Turkish. Names and short source lines stay.
    /// A reply with nothing to remove comes back exactly as it was.
    public static func dropForeignSentences(_ text: String) -> String {
        var removed = false
        let lines = text.components(separatedBy: "\n").map { line -> String in
            var kept: [String] = []
            for sentence in sentences(of: line) {
                let words = sentence.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                let english = words.filter { englishWords.contains($0) }.count
                let turkishLetters = sentence.contains { "çğıöşüÇĞİÖŞÜ".contains($0) }
                if english >= 3 && !turkishLetters { removed = true } else { kept.append(sentence) }
            }
            return kept.joined(separator: " ")
        }
        guard removed else { return text }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Sentences end at . ! ? … followed by a space (so 14.30 and 3.5 stay whole).
    private static func sentences(of line: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(line)
        for (index, character) in characters.enumerated() {
            current.append(character)
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            if ".!?…".contains(character), next == " " {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { result.append(rest) }
        return result
    }

    /// A reply cut by the token limit ends at its last full sentence instead of mid-word.
    public static func completeSentences(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let end = trimmed.lastIndex(where: { ".!?…".contains($0) }) else { return trimmed + "…" }
        return String(trimmed[...end])
    }

    /// The user asked for the whole answer out loud, not the short spoken preview.
    public static func wantsDetail(_ request: String) -> Bool {
        let query = WakeWord.fold(request)
        return ["ayrıntılı", "detaylı", "uzun anlat", "uzunca", "uzun bir cümle", "tamamını oku", "sesli oku", "baştan sona", "tek tek anlat", "devamını oku", "devamını söyle", "devam et", "devam edebilirsin", "konuşmaya devam", "anlatmaya devam"].contains(where: { query.contains($0) })
    }

    public static func chunks(_ text: String, maxLength: Int = 220) -> [String] {
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if ".!?…".contains(character) {
                sentences.append(collapse(current))
                current = ""
            }
        }
        sentences.append(collapse(current))
        sentences = sentences.filter { !$0.isEmpty }

        // A short piece is merged forward into the next one; a short last piece stays on its own.
        var merged: [String] = []
        var carry = ""
        for sentence in sentences {
            let piece = carry.isEmpty ? sentence : carry + " " + sentence
            if piece.count < 25 { carry = piece } else { merged.append(piece); carry = "" }
        }
        if !carry.isEmpty { merged.append(carry) }

        var out: [String] = []
        for var piece in merged {
            while piece.count > maxLength {
                let limit = piece.index(piece.startIndex, offsetBy: maxLength)
                let head = piece[..<limit]
                var cut = limit
                if let comma = head.lastIndex(of: ","), comma > piece.startIndex {
                    cut = piece.index(after: comma)
                } else if let space = head.lastIndex(of: " "), space > piece.startIndex {
                    cut = space
                }
                out.append(collapse(String(piece[..<cut])))
                piece = collapse(String(piece[cut...]))
            }
            if !piece.isEmpty { out.append(piece) }
        }
        return out
    }

    static func collapse(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value == 0xFE0F || scalar.value == 0x200D { return true }
        let p = scalar.properties
        return p.isEmojiPresentation || (p.isEmoji && scalar.value > 0x238C)
    }
}

extension SpeechText {
    public static func englishTitle(_ line:String) -> String? {
        guard line.hasPrefix("Çalıyor: ") else { return nil }
        let title = String(line.dropFirst(9))
        #if canImport(NaturalLanguage)
        let detector = NLLanguageRecognizer()
        detector.languageConstraints = [.turkish,.english,.spanish,.french,.german,.russian]
        detector.processString(title)
        return detector.dominantLanguage == .english ? title : nil
        #else
        return nil
        #endif
    }
}
