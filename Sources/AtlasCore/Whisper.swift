import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum WhisperModel: String, CaseIterable {
    case turbo, small

    public var repo: String {
        switch self {
        case .turbo: return "mlx-community/whisper-large-v3-turbo"
        case .small: return "mlx-community/whisper-small-mlx"
        }
    }

    public var displayName: String {
        switch self {
        case .turbo: return "Büyük — en doğru (1,6 GB)"
        case .small: return "Küçük — daha hafif (~500 MB)"
        }
    }
}

/// Drops what Whisper "hears" in silence or noise (subtitle credits, YouTube outros) and empty results.
public enum TranscriptFilter {
    static let hallucinations = ["altyazı", "izlediğiniz için", "abone ol", "thanks for watching", "thank you for watching", "subtitles by"]

    public static func clean(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return nil }
        let folded = trimmed.lowercased(with: Locale(identifier: "tr_TR"))
        var candidate = trimmed
        if case .command(let rest) = WakeWord.parse(trimmed) { candidate = rest }
        let shortPhrase = WakeWord.fold(candidate).replacingOccurrences(of: "ıngilizce", with: "ingilizce")
        if shortPhrase.range(of: #"^(?:türkçe (?:ve )?)?ingilizce karışık(?: konuşma)?$"#,options:.regularExpression) != nil { return nil }
        if hallucinations.contains(where: { folded.contains($0) }) { return nil }
        // Random English with no wake word and no Turkish letter is not a command ("rastgele İngilizce kelimeler").
        if candidate == trimmed, !trimmed.contains(where: { "çğıöşüÇĞİÖŞÜ".contains($0) }) {
            let words = folded.split(whereSeparator: { !$0.isLetter }).map(String.init)
            if words.filter({ SpeechText.englishWords.contains($0) }).count >= 3 { return nil }
        }
        // Repetition is a decoder failure, not a command. Never salvage a command
        // prefix from a suspect transcript. Keep short emphatic repetitions.
        let tokens = folded.split { !$0.isLetter && !$0.isNumber }
        if tokens.count >= 5 {
            for width in 1...min(6, tokens.count / 4) {
                let required = width == 1 ? 5 : 4
                let length = width * required
                guard tokens.count >= length else { continue }
                for start in 0...(tokens.count - length) {
                    let head = tokens[start..<(start + length - width)]
                    if head.elementsEqual(tokens[(start + width)..<(start + length)]) { return nil }
                }
            }
        }
        return collapseRepeatedSentences(trimmed)
    }

    /// Whisper sometimes writes the same short sentence twice ("Nasılsın? Nasılsın?"); keep one.
    static func collapseRepeatedSentences(_ text: String) -> String {
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if ".!?…".contains(character) {
                sentences.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { sentences.append(rest) }
        guard sentences.count >= 2 else { return text }
        let keys = sentences.map { WakeWord.fold($0) }
        return Set(keys).count == 1 ? sentences[0] : text
    }
}

/// Energy-based speech detector with an adaptive noise floor. Feed one audio buffer's RMS at a time.
public struct VoiceActivity {
    public enum Event: Equatable { case none, started, ended }

    public var noiseFloor: Float = 0.01
    public private(set) var inSpeech = false
    private var onset: Double = 0
    private var silence: Double = 0
    private var spoken: Double = 0
    private var musicAge: Double = 0
    private var musicFloor: Float = 0

    let startAfter: Double = 0.08
    let endAfterSilence: Double = 0.55
    let maxUtterance: Double = 15

    public init() {}

    var threshold: Float { max(0.0035, noiseFloor * 2.6) }

    public func wakeSilenceLevel(music: Bool) -> Float {
        music ? max(0.003, musicFloor * 1.32) : threshold * 0.6
    }

    public mutating func feed(rms: Float, duration: Double, music: Bool = false) -> Event {
        if music {
            // Track the background while waiting for the call, then freeze
            // that estimate so a return to the song counts as end of speech.
            if !inSpeech {
                musicAge += duration
                if musicAge <= 0.24 {
                    musicFloor += (rms - musicFloor) * 0.28
                    return .none
                }
                if rms > max(0.005, musicFloor * 1.9) {
                    onset += duration
                } else {
                    onset = max(0, onset - duration * 0.65)
                    musicFloor += (rms - musicFloor) * 0.065
                }
                guard onset >= 0.095 else { return .none }
                resumeSpeech()
                return .started
            }
            spoken += duration
            silence = rms > max(0.003, musicFloor * 1.32) ? 0 : silence + duration
            if silence >= 0.42 || spoken >= 4.5 {
                inSpeech = false
                return .ended
            }
            return .none
        }
        musicAge = 0
        musicFloor = 0
        if !inSpeech {
            if rms > threshold {
                onset += duration
                if onset >= startAfter {
                    inSpeech = true
                    onset = 0
                    silence = 0
                    spoken = 0
                    return .started
                }
            } else {
                onset = 0
                // Settle quickly in a quiet room without treating a single click as speech.
                let weight: Float = rms < noiseFloor ? 0.24 : 0.025
                noiseFloor += (rms - noiseFloor) * weight
            }
            return .none
        }

        spoken += duration
        silence = rms >= threshold * 0.6 ? 0 : silence + duration
        if silence >= endAfterSilence || spoken >= maxUtterance {
            inSpeech = false
            return .ended
        }
        return .none
    }
}

public enum WAVEncoder {
    /// Mono 16-bit PCM WAV.
    public static func pcm16(samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(bytes))
        for sample in samples {
            let finite = sample.isFinite ? sample : 0
            append(Int16(max(-1, min(1, finite)) * 32767))
        }
        return data
    }
}

public enum WhisperRequest {
    public static let port = 5592

    public static func transcribe(wav: Data, port: Int, preview: Bool = false) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/transcribe")!)
        request.httpMethod = "POST"
        request.setValue("audio/wav", forHTTPHeaderField: "content-type")
        if preview { request.setValue("1",forHTTPHeaderField:"X-Atlas-Wake") }
        request.timeoutInterval = preview ? 2 : 12
        request.httpBody = wav
        return request
    }

    public static func health(port: Int) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!)
        request.timeoutInterval = 2
        return request
    }

    /// Scores a clip with the local "Hey Atlas" wake-word model (127.0.0.1 only).
    public static func wake(wav: Data, port: Int) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/wake")!)
        request.httpMethod = "POST"
        request.setValue("audio/wav", forHTTPHeaderField: "content-type")
        request.timeoutInterval = 2
        request.httpBody = wav
        return request
    }

    /// A server already on the port is reused only if it runs the same model with the same wake setting.
    public static func healthMatches(_ data: Data, model: String, wake: Bool, speaker: Bool = false) -> Bool {
        guard let health = try? JSONDecoder().decode(JSONValue.self, from: data) else { return false }
        return health["model"]?.stringValue == model && (health["wake"]?.boolValue ?? false) == wake
            && (health["speaker"]?.boolValue ?? false) == speaker && health["version"]?.doubleValue == Double(serverVersion)
    }

    public static func parseScore(_ data: Data) -> Double? {
        (try? JSONDecoder().decode(JSONValue.self, from: data))?["score"]?.doubleValue
    }

    public static func parse(_ data: Data) -> String? {
        (try? JSONDecoder().decode(JSONValue.self, from: data))?["text"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension PiperPaths {
    public var hfHome: URL { base.appendingPathComponent("hf") }

    public func whisperMarker(_ model: WhisperModel) -> URL {
        base.appendingPathComponent("whisper-\(model.rawValue).ok")
    }

    public func isWhisperInstalled(_ model: WhisperModel, fileExists: (String) -> Bool) -> Bool {
        fileExists(python.path) && fileExists(whisperMarker(model).path)
    }

    public var wakeModel: URL { base.appendingPathComponent("wake/hey_atlas.onnx") }
    public var wakeMarker: URL { base.appendingPathComponent("wake.ok") }

    public func isWakeModelInstalled(fileExists: (String) -> Bool) -> Bool {
        fileExists(python.path) && fileExists(wakeModel.path) && fileExists(wakeMarker.path)
    }
}

/// The small "Hey Atlas" model decides whether a sound is worth sending to Whisper at all.
public enum WakeGate: Equatable {
    case accept, reject, fallback
    /// Low on purpose: the model was trained on English voices and scores Turkish "Hey Atlas" low.
    /// Only sounds the model scores near zero are skipped; Whisper checks the rest for the word "Atlas".
    public static let threshold = 0.02

    public static func label(_ score: Double) -> String {
        func comma(_ value: Double) -> String { String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",") }
        return "Hey Atlas puanı \(comma(score)) (eşik \(comma(threshold)))"
    }

    /// A short clip the model is sure about is the call itself, so ATLAS can answer without a second look by Whisper.
    /// Longer clips may hold a command after the name and still go to Whisper.
    public static func isClearCall(score: Double?, clipSeconds: Double) -> Bool {
        guard let score else { return false }
        return score >= 0.5 && clipSeconds <= 2.0
    }

    /// nil means the model could not answer: let Whisper decide, as before.
    public static func decide(_ score: Double?) -> WakeGate {
        guard let score else { return .fallback }
        return score >= threshold ? .accept : .reject
    }
}

/// Bounded 16 kHz mono pre-roll. Transfer the onset once, even if playback
/// takes a few callbacks to unwind. No additional Whisper calls during speech.
public struct SpeechInterruption {
    private var lead: [Float] = []
    private var voiced = 0
    private var recentVoice = [Bool]()
    private var partialPower: Float = 0
    private var partialCount = 0
    private var echoFloor: Float = 0
    public private(set) var pending = false

    public init() {}

    public mutating func resetMonitor() {
        guard !pending else { return }
        self = SpeechInterruption()
    }

    public mutating func push(_ samples: [Float], rms: Float, floor: Float, echoControl: Bool) -> Bool {
        if pending {
            lead.append(contentsOf: samples.prefix(max(0, 32_000 - lead.count)))
            return false
        }
        lead.append(contentsOf: samples)
        if lead.count > 6400 { lead.removeFirst(lead.count - 6400) }
        let threshold = max(echoControl ? 0.018 : 0.04, floor * 3)
        voiced = rms > threshold ? voiced + samples.count : 0
        guard voiced >= (echoControl ? 2400 : 3520) else { return false }
        pending = true
        return true
    }

    /// Called only during an answer. The gate operates on 10 ms frames so
    /// a brief unvoiced consonant doesn't reset the whole word.
    public mutating func pushSpeaking(_ samples: [Float], floor: Float,
                                      reference: PlaybackReference?, position: TimeInterval) -> Bool {
        if pending {
            lead.append(contentsOf: samples.prefix(max(0, 32_000 - lead.count)))
            return false
        }
        lead.append(contentsOf: samples)
        if lead.count > 4000 { lead.removeFirst(lead.count - 4000) }
        let threshold = max(reference == nil ? 0.014 : 0.0045, floor * 2.3, echoFloor * 1.45)
        var candidate = false
        for sample in samples {
            partialPower += sample * sample
            partialCount += 1
            guard partialCount == 160 else { continue }
            let level = (partialPower / 160).squareRoot()
            partialCount = 0
            partialPower = 0
            recentVoice.append(level > threshold)
            if recentVoice.count > 12 { recentVoice.removeFirst() }
            let needed = reference == nil ? 9 : 6
            if level > threshold && recentVoice.suffix(needed + 3).filter({ $0 }).count >= needed {
                candidate = true
            }
        }
        echoFloor *= 0.85
        guard candidate else { return false }
        if let reference, reference.matches(lead.suffix(1280), position: position) {
            let tail = lead.suffix(1280)
            let rms = (tail.reduce(Float.zero) { $0 + $1 * $1 } / Float(tail.count)).squareRoot()
            echoFloor = max(echoFloor, min(0.007, rms))
            recentVoice.removeAll(keepingCapacity: true)
            return false
        }
        pending = true
        return true
    }

    /// Level changes nominate a candidate. Only an independently transcribed
    /// wake phrase can authorize stopping the speaker.
    public var verificationWindow: [Float]? {
        guard pending, lead.count >= 11520 else { return nil }
        return lead
    }

    public static func confirmsWake(_ input: String?, playback: String) -> Bool {
        guard let input, let clean = TranscriptFilter.clean(input),
              WakeWord.parse(clean) != .none else { return false }
        let reply = WakeWord.fold(playback)
        let phrase = WakeWord.fold(clean)
        if (" " + reply + " ").contains(" " + phrase + " ") { return false }
        if case .wakeOnly = WakeWord.parse(clean), reply.split(separator: " ").contains("atlas") { return false }
        return true
    }

    public mutating func take() -> [Float] {
        guard pending else { return [] }
        defer { self = SpeechInterruption() }
        return lead
    }

    public static func discard(_ input: String, playback: String) -> Bool {
        if !playback.isEmpty, WakeWord.parse(input) == .wakeOnly { return true }
        let words = WakeWord.fold(input).split(separator: " ")
        if ["dur","sus","bekle","atlas dur","atlas sus","atlas bekle","konuşmayı kes"].contains(words.joined(separator: " ")) { return true }
        let output = WakeWord.fold(playback).split(separator: " ")
        guard !output.isEmpty, !words.isEmpty else { return false }
        if words == output { return true }
        guard words.count >= 2 else { return false }
        let spoken = Set(output)
        return words.filter { spoken.contains($0) }.count * 5 >= words.count * 4
    }
}

extension VoiceActivity {
    public mutating func resumeSpeech() {
        inSpeech = true
        onset = 0
        silence = 0
        spoken = 0
    }
}


/// Keep retrying a lost input while listening is enabled. A stream of
/// zero-valued buffers is a live (possibly muted) input and needs no reset.
public struct InputRecovery {
    public private(set) var attempts = 0
    public init() {}
    public mutating func nextDelay() -> TimeInterval {
        let delays: [TimeInterval] = [0.4, 1, 2, 4, 8]
        let delay = delays[min(attempts, delays.count - 1)]
        attempts = min(attempts + 1, delays.count)
        return delay
    }
    public mutating func connected() { attempts = 0 }
    public func shouldReconnect(_ state: MicrophoneHealth.State) -> Bool { state == .stalled }
}

/// Monotonic times only. No samples or transcripts are retained here.
public struct MicrophoneHealth {
    public enum State: Equatable { case waiting, receiving, silent, stalled }
    private let started: TimeInterval
    private var lastBuffer: TimeInterval?
    private var lastSignal: TimeInterval?

    public init(now: TimeInterval) { started = now }

    public mutating func observe(rms: Float, now: TimeInterval) {
        guard rms.isFinite else { return }
        lastBuffer = now
        if rms > 0.000001 { lastSignal = now }
    }

    public func state(at now: TimeInterval) -> State {
        if now - (lastBuffer ?? started) >= 3 { return .stalled }
        if now - (lastSignal ?? started) >= 4 { return .silent }
        return lastSignal == nil ? .waiting : .receiving
    }
}

/// A short-window comparison against the local Piper waveform. Work at 4 kHz
/// and search over plausible audio output, input, and callback latency.
public struct PlaybackReference {
    private let samples: [Float]
    let envelope: [Float] // one value per 20 ms
    let full: [Float] // 16 kHz, for the echo canceller
    private static let rate = 4000

    public init?(wav: Data) {
        // Piper sends little-endian mono PCM16 WAV. Unsupported audio takes
        // the conservative path instead of guessing the playback format.
        let bytes = [UInt8](wav)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i+1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i+2) << 16 }
        guard bytes.count >= 44, bytes.prefix(4).elementsEqual("RIFF".utf8),
              bytes[8..<12].elementsEqual("WAVE".utf8) else { return nil }
        var offset = 12
        var sampleRate = 0
        while offset + 8 <= bytes.count {
            let name = bytes[offset..<(offset+4)]
            let length = u32(offset + 4)
            offset += 8
            guard length <= bytes.count - offset else { return nil }
            if name.elementsEqual("fmt ".utf8) {
                guard length >= 16, u16(offset) == 1, u16(offset+2) == 1,
                      u16(offset+14) == 16 else { return nil }
                sampleRate = u32(offset+4)
            } else if name.elementsEqual("data".utf8) {
                guard (8000...96000).contains(sampleRate), length >= 2 else { return nil }
                let count = length / 2
                var reduced = [Float]()
                reduced.reserveCapacity(count * Self.rate / sampleRate)
                var start = 0
                while start < count {
                    let end = (reduced.count + 1) * sampleRate / Self.rate
                    guard end <= count else { break }
                    var total = 0
                    for i in start..<end { total += Int(Int16(truncatingIfNeeded: u16(offset + i*2))) }
                    reduced.append(Float(total) / (32768 * Float(end - start)))
                    start = end
                }
                samples = Array(repeating: 0, count: 320) + reduced
                envelope = Self.makeEnvelope(reduced[...])
                func sample(_ i: Int) -> Float { Float(Int16(truncatingIfNeeded: u16(offset + min(i, count - 1) * 2))) / 32768 }
                let ratio = Double(sampleRate) / 16_000
                full = (0..<Int(Double(count) / ratio)).map { i in
                    let place = Double(i) * ratio, base = Int(place), part = Float(place - Double(base))
                    return sample(base) * (1 - part) + sample(base + 1) * part
                }
                return
            }
            offset += length + (length & 1)
        }
        return nil
    }

    /// Match the shape independently of speaker volume and polarity.
    func matches(_ microphone: ArraySlice<Float>, position: TimeInterval) -> Bool {
        guard position.isFinite, position >= 0,
              position < Double(samples.count) / Double(Self.rate) + 1 else { return false }
        let count = min(320, microphone.count / 4)
        guard count >= 200, samples.count >= count else { return false }
        let cursor = 320 + Int(position * Double(Self.rate))
        let first = max(0, cursor - count - 1400)
        let last = min(samples.count - count, cursor - count + 120)
        guard first <= last else { return false }
        var probe = [Float]()
        probe.reserveCapacity(count)
        var energy: Float = 0
        for i in stride(from: microphone.endIndex - count * 4, to: microphone.endIndex, by: 4) {
            let sample = (microphone[i] + microphone[i+1] + microphone[i+2] + microphone[i+3]) * 0.25
            probe.append(sample)
            energy += sample * sample
        }
        guard energy > 0.000001 else { return false }
        var power = samples[first..<(first+count)].reduce(Float.zero) { $0 + $1 * $1 }
        for start in first...last {
            if start > first {
                let before = samples[start-1], after = samples[start+count-1]
                power += after*after - before*before
            }
            guard power > 0.0001 else { continue }
            var dot: Float = 0
            for i in 0..<count { dot += probe[i] * samples[start+i] }
            if dot * dot > 0.16 * energy * power { return true }
        }
        return false
    }
}

/// One instance per input tap. Record delivery on the audio callback so a
/// busy UI or synchronous Apple event cannot masquerade as a lost microphone.
/// The audio thread skips a measurement rather than waiting for a reader.
public final class InputHeartbeat: @unchecked Sendable {
    private let lock = NSLock()
    private var health: MicrophoneHealth

    public init(now: TimeInterval) { health = MicrophoneHealth(now: now) }

    public func observe(rms: Float, now: TimeInterval) {
        guard lock.try() else { return }
        defer { lock.unlock() }
        health.observe(rms: rms, now: now)
    }

    public func state(at now: TimeInterval) -> MicrophoneHealth.State {
        lock.lock()
        defer { lock.unlock() }
        return health.state(at: now)
    }
}
