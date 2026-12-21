import Foundation

/// Simple spoken commands that need no model: answered on the Mac in a few milliseconds.
public enum LocalCommand: Equatable {
    case stopSpeaking, time, volumeUp, volumeDown, mute, nextTrack, previousTrack

    private static let phrases: [String: LocalCommand] = [
        "sus": .stopSpeaking, "sustur": .stopSpeaking, "tamam sus": .stopSpeaking, "sus artık": .stopSpeaking,
        "sus lütfen": .stopSpeaking, "sessiz ol": .stopSpeaking, "sessiz ol lütfen": .stopSpeaking,
        "saat kaç": .time, "şimdi saat kaç": .time, "saat kaç oldu": .time, "saat kaç şimdi": .time, "saati söyle": .time,
        "sesi aç": .volumeUp, "sesi biraz aç": .volumeUp, "sesi yükselt": .volumeUp, "sesi artır": .volumeUp, "sesi arttır": .volumeUp,
        "sesi kıs": .volumeDown, "sesi biraz kıs": .volumeDown, "sesi azalt": .volumeDown, "sesi düşür": .volumeDown,
        "sessize al": .mute, "sesi tamamen kapat": .mute, "sesi kapat": .mute,
        "sonraki şarkı": .nextTrack, "sonraki şarkıya geç": .nextTrack, "sıradaki şarkı": .nextTrack, "sıradaki şarkıya geç": .nextTrack,
        "bir sonraki şarkı": .nextTrack, "şarkıyı geç": .nextTrack,
        "önceki şarkı": .previousTrack, "önceki şarkıya dön": .previousTrack, "bir önceki şarkı": .previousTrack,
    ]

    public static func parse(_ utterance: String) -> LocalCommand? {
        var text = utterance
        if case .command(let rest) = WakeWord.parse(utterance) { text = rest }
        return phrases[WakeWord.fold(text)]
    }

    /// "Saat 19.31." in the given time zone.
    public static func timeReply(now: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH.mm"
        return "Saat " + formatter.string(from: now) + "."
    }
}
