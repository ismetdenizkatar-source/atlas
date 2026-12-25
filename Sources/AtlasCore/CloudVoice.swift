import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The optional online voice (Google Chirp 3 HD). Only the sentence ATLAS says is sent, never the user's recording.
public enum CloudVoice {
    public static let voice = "tr-TR-Chirp3-HD-Achird"
    public static let title = "Achird (Google, internet gerekir)"

    public enum Failure: Error, Equatable {
        case badKey, notAllowed, limit, offline
        public var text: String {
            switch self {
            case .badKey: return "Google anahtarı geçersiz. Ayarlar → Ses bölümünden yenisini ekleyebilirsin."
            case .notAllowed: return "Google bu anahtara izin vermedi. Projede Cloud Text-to-Speech API açık ve faturalandırma bağlı olmalı; anahtar başka API'lere kısıtlanmışsa bunu da ekle."
            case .limit: return "Google sesinin kullanım sınırına ulaşıldı."
            case .offline: return "Google sesine ulaşamadım."
            }
        }
    }

    public static func request(_ text: String, key: String, speed: VoiceSpeed) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://texttospeech.googleapis.com/v1/text:synthesize")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // In a header, so the key never appears in an address.
        request.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        let rate = (100 / speed.lengthScale).rounded() / 100
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "input": ["text": text],
            "voice": ["languageCode": "tr-TR", "name": voice],
            "audioConfig": ["audioEncoding": "LINEAR16", "speakingRate": rate],
        ])
        return request
    }

    public static func audio(_ data: Data, status: Int) -> Result<Data, Failure> {
        let root = try? JSONDecoder().decode(JSONValue.self, from: data)
        switch status {
        case 200:
            guard let text = root?["audioContent"]?.stringValue, let audio = Data(base64Encoded: text), audio.count > 44 else { return .failure(.offline) }
            return .success(audio)
        case 400, 401:
            let message = root?["error"]?["message"]?.stringValue ?? ""
            return .failure(status == 401 || message.contains("API key") ? .badKey : .offline)
        case 403: return .failure(.notAllowed)
        case 429: return .failure(.limit)
        default: return .failure(.offline)
        }
    }
}

/// Counts the characters sent this month and stops before Google's free million is used up.
public final class CloudMeter {
    public static let limit = 900_000
    private let defaults: UserDefaults
    private let now: () -> Date

    public init(defaults: UserDefaults, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
    }

    /// Google counts months in Pacific time.
    private var month: String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        let parts = calendar.dateComponents([.year, .month], from: now())
        return "\(parts.year ?? 0)-\(parts.month ?? 0)"
    }

    public var used: Int { defaults.string(forKey: "cloudVoice.month") == month ? defaults.integer(forKey: "cloudVoice.used") : 0 }

    /// Counts the text and says whether it may be sent.
    public func spend(_ text: String) -> Bool {
        let total = used + text.unicodeScalars.count
        guard total <= Self.limit else { return false }
        defaults.set(month, forKey: "cloudVoice.month")
        defaults.set(total, forKey: "cloudVoice.used")
        return true
    }

    public var summary: String { "Bu ay \(used) / \(Self.limit) karakter kullanıldı." }
}

extension Settings {
    public var cloudVoice: Bool {
        get { defaults.bool(forKey: "cloudVoice.on") }
        set { defaults.set(newValue, forKey: "cloudVoice.on") }
    }
}
