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

    /// Keep the original answer in chat. Only shorten the audio.
    public static func spokenReply(_ reply: String, request: String) -> String {
        let text = forSpeech(reply)
        let query = WakeWord.fold(request)
        if ["ayrıntılı", "detaylı", "uzun anlat", "tamamını oku", "sesli oku", "baştan sona", "tek tek anlat"].contains(where: { query.contains($0) }) { return text }
        var result = ""
        var sentence = ""
        var count = 0
        for word in text.split(separator: " ") {
            let piece = sentence.isEmpty ? String(word) : sentence + " " + word
            if result.count + piece.count + (result.isEmpty ? 0 : 1) > 160 {
                if !result.isEmpty { return result }
                guard !sentence.isEmpty else { return "Yanıtı ekrana yazdım." }
                return sentence.count == 160 ? sentence : sentence + "…"
            }
            sentence = piece
            if let last = word.last, ".!?…".contains(last) {
                result += (result.isEmpty ? "" : " ") + sentence
                sentence = ""
                count += 1
                if count == 2 { return result }
            }
        }
        return text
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
