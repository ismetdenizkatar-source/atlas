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
        if hallucinations.contains(where: { folded.contains($0) }) { return nil }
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
        return trimmed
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

    let startAfter: Double = 0.1
    let endAfterSilence: Double = 0.55
    let maxUtterance: Double = 15

    public init() {}

    var threshold: Float { max(0.015, noiseFloor * 3) }

    public mutating func feed(rms: Float, duration: Double) -> Event {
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
                noiseFloor = noiseFloor * 0.98 + rms * 0.02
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
        for sample in samples { append(Int16(max(-1, min(1, sample)) * 32767)) }
        return data
    }
}

public enum WhisperRequest {
    public static let port = 5592

    public static func transcribe(wav: Data, port: Int) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/transcribe")!)
        request.httpMethod = "POST"
        request.setValue("audio/wav", forHTTPHeaderField: "content-type")
        request.timeoutInterval = 30
        request.httpBody = wav
        return request
    }

    public static func health(port: Int) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!)
        request.timeoutInterval = 2
        return request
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
}
