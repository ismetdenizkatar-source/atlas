import Foundation

/// A single early decode per utterance. Keep recording while it runs. A
/// short pause may be the comma in "Atlas, ...", so only accept a verified
/// standalone wake word and invalidate the preview if speech resumes.
public struct WakePreview {
    public enum Action { case wait, decode, discard, accept }
    private var peak: Float = 0
    private var age = 0.0
    private var resumed = 0.0
    private var requested = false
    private var invalidated = false
    private var confirmed = false
    public private(set) var quiet = 0.0

    public init() {}

    public mutating func decoded(_ text: String?) -> Action {
        guard !invalidated, requested, let text, WakeWord.parse(text) == .wakeOnly else { return .wait }
        confirmed = true
        return quiet >= 0.24 ? .accept : .wait
    }

    public mutating func feed(rms: Float, duration: Double, ambient: Float, music: Bool) -> Action {
        guard !invalidated, rms.isFinite, duration > 0 else { return .wait }
        age += duration
        peak = max(peak, rms)
        let threshold = max(0.002, ambient, peak * (music ? 0.31 : 0.15))
        if rms < threshold {
            quiet += duration
            resumed = 0
        } else {
            quiet = 0
            if requested {
                resumed += duration
                if resumed >= 0.035 {
                    invalidated = true
                    return .discard
                }
            }
        }
        if confirmed && quiet >= 0.24 { return .accept }
        if !requested, age >= 0.30, age <= 1.25, quiet >= 0.14, peak > 0 {
            requested = true
            return .decode
        }
        return .wait
    }
}

/// Timing is measured from the last detected speech frame, not when the
/// microphone was opened. Contains no audio, device ID or transcript.
public struct WakeTiming {
    public let lastVoice: TimeInterval
    public let decoding: TimeInterval
    public let recognized: TimeInterval

    public init(lastVoice: TimeInterval, decoding: TimeInterval, recognized: TimeInterval) {
        self.lastVoice = lastVoice
        self.decoding = decoding
        self.recognized = recognized
    }

    public func label(started: TimeInterval) -> String? {
        let values = [decoding-lastVoice, recognized-decoding, started-recognized]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 120 }) else { return nil }
        let ms = values.map { Int(($0 * 1000).rounded()) }
        return "Ses sonu \(ms[0]) · Tanıma \(ms[1]) · Yanıt \(ms[2]) ms"
    }
}
