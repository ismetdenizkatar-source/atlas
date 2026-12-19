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

    static func fold(_ s: String) -> String {
        let lowered = s.lowercased(with: Locale(identifier: "tr_TR"))
        let stripped = lowered.replacingOccurrences(of: #"[.,!?…;:]"#, with: " ", options: .regularExpression)
        return SpeechText.collapse(stripped)
    }
}
