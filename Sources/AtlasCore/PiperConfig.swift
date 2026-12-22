import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Turkish voices published on rhasspy/piper-voices (main). Today that is DFKI alone;
/// Fahrettin and Fettah exist only in unmerged pull requests and 404 on download.
public enum VoiceChoice: String, CaseIterable {
    case dfki = "tr_TR-dfki-medium"

    public var displayName: String {
        switch self {
        case .dfki: return "DFKI (erkek)"
        }
    }
}

public enum VoiceSpeed: String, CaseIterable {
    case slow, normal, fast

    public var lengthScale: Double {
        switch self {
        case .slow: return 1.15
        case .normal: return 1.0
        case .fast: return 0.87
        }
    }

    public var displayName: String {
        switch self {
        case .slow: return "Yavaş"
        case .normal: return "Normal"
        case .fast: return "Hızlı"
        }
    }
}

/// Where Piper lives on the Mac and how its local server is started.
/// How much the voice varies in melody and rhythm. "Doğal" keeps the voice's own settings.
public enum VoiceTone: String, CaseIterable {
    case natural, calm, lively

    public var displayName: String {
        switch self {
        case .natural: return "Doğal"
        case .calm: return "Sakin"
        case .lively: return "Canlı"
        }
    }

    var variation: (pitch: Double, rhythm: Double)? {
        switch self {
        case .natural: return nil
        case .calm: return (0.4, 0.55)
        case .lively: return (0.85, 0.95)
        }
    }
}

extension Settings {
    public var tone: VoiceTone {
        get { defaults.string(forKey: "voiceTone").flatMap(VoiceTone.init(rawValue:)) ?? .natural }
        set { defaults.set(newValue.rawValue, forKey: "voiceTone") }
    }
}

public struct PiperPaths {
    public static let port = 5591
    public let base: URL

    public init(base: URL) { self.base = base }

    public var python: URL { base.appendingPathComponent("venv/bin/python") }
    public var voices: URL { base.appendingPathComponent("voices") }

    public func isInstalled(fileExists: (String) -> Bool) -> Bool {
        fileExists(python.path)
            && fileExists(voices.appendingPathComponent(VoiceChoice.dfki.rawValue + ".onnx").path)
    }

    public func serverArguments(voice: VoiceChoice, port: Int) -> [String] {
        ["-m", "piper_tts.http_server",
         "-m", voice.rawValue,
         "--data-dir", voices.path,
         "--download-dir", voices.path,
         "--host", "127.0.0.1",
         "--port", "\(port)"]
    }
}

public enum PiperRequest {
    static func url(_ path: String, port: Int) -> URL { URL(string: "http://127.0.0.1:\(port)/\(path)")! }

    public static func synthesize(text: String, voice: VoiceChoice, speed: VoiceSpeed, tone: VoiceTone = .natural, port: Int) -> URLRequest {
        var request = URLRequest(url: url("synthesize", port: port))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.timeoutInterval = 30
        var body: [String: Any] = ["text": text, "voice": voice.rawValue, "length_scale": speed.lengthScale]
        if let variation = tone.variation {
            body["noise_scale"] = variation.pitch
            body["noise_w_scale"] = variation.rhythm
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    public static func health(port: Int) -> URLRequest {
        var request = URLRequest(url: url("health", port: port))
        request.timeoutInterval = 2
        return request
    }
}
