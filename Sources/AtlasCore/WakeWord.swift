import Foundation

/// "Atlas" at the start of an utterance wakes ATLAS; a few whole phrases end a conversation.
public enum WakeWord {
    public enum Result: Equatable { case none, wakeOnly, command(String) }

    private static let wake = try! NSRegularExpression(
        pattern: #"^(?:(?:hey|selam|merhaba|tamam|peki)[\s,]+)?atlas(?=$|[\s,.:;!?…-])[\s,.:;!?…-]*"#,
        options: [.caseInsensitive])

    private static let endPhrases: Set<String> = [
        "tamam teşekkürler", "teşekkürler", "teşekkür ederim", "sağ ol", "sağol", "bu kadar",
        "görüşürüz", "tamam bu kadar", "dinlemeyi kapat", "kapat",
        "hoşça kal", "hoşçakal", "sonra görüşürüz", "görüşmek üzere", "iyi geceler", "hadi görüşürüz",
    ]

    public static func parse(_ transcript: String) -> Result {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(text.startIndex..., in: text)
        guard let match = wake.firstMatch(in: text, range: range),
              let matched = Range(match.range, in: text) else { return .none }
        let rest = text[matched.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? .wakeOnly : .command(rest)
    }

    /// This ends the entire ATLAS listening session, including the wake loop.
    public static func microphoneOff(_ transcript: String) -> Bool {
        var command = transcript
        if case .command(let rest) = parse(transcript) { command = rest }
        let q = fold(command)
        return q.range(of: #"^(?:lütfen )?(?:mikrofon(?:u|unu)?|dinleme modu(?:nu|n)?|dinlemeyi|sesli dinlemeyi) (?:kapat|durdur|kapatır mısın|durdurur musun|kapatabilir misin|devre dışı bırak)(?: lütfen)?$"#, options: .regularExpression) != nil
    }

    public static func isEnd(_ utterance: String) -> Bool {
        endPhrases.contains(fold(utterance))
    }

    /// "Bir saniye": the user is thinking; wait without answering.
    public static func isHold(_ utterance: String) -> Bool {
        var text = utterance
        if case .command(let rest) = parse(utterance) { text = rest }
        let q = fold(text)
        return q.range(of: #"^(?:dur |bekle |tamam )?(?:bir (?:saniye|dakika|dk|sn)|bi saniye|bi dakika)(?: dur| bekle| lütfen| bir düşüneyim)?$"#, options: .regularExpression) != nil
            || q == "bekle" || q == "dur bir"
    }

    /// The user said "playlist" or an emoji, so the name cannot be a song.
    public static func mentionsPlaylist(_ text: String) -> Bool {
        let q = fold(text)
        return ["playlist", "liste", "emoji"].contains { q.contains($0) }
    }

    static func fold(_ s: String) -> String {
        let lowered = s.lowercased(with: Locale(identifier: "tr_TR"))
        let stripped = lowered.replacingOccurrences(of: #"[.,!?…;:]"#, with: " ", options: .regularExpression)
        return SpeechText.collapse(stripped)
    }
}

/// Decides whether a transcript stopped in the middle of a sentence, so the next words belong to it.
public enum EndpointPolicy {
    private static let dangling: Set<String> = [
        "ve", "ile", "ama", "fakat", "çünkü", "için", "üzerinden", "üzerinde", "bir", "şu", "bu", "o", "bana", "benim", "sonra",
        "yani", "mesela", "şunu", "bunu", "hem", "veya", "ya", "gibi", "kadar", "bana",
    ]

    public static func looksIncomplete(_ transcript: String) -> Bool {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if text.hasSuffix(",") || text.hasSuffix("…") || text.hasSuffix("...") { return true }
        if case .wakeOnly = WakeWord.parse(text) { return false }
        let words = WakeWord.fold(text).split(separator: " ").map(String.init)
        guard let last = words.last else { return false }
        return dangling.contains(last)
    }
}
