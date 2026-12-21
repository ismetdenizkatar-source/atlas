import Foundation

/// The user's name (UserDefaults) and Claude key (SecretStore).
public final class Settings {
    static let userNameKey = "userName"

    private let defaults: UserDefaults
    private let secrets: SecretStore

    public init(defaults: UserDefaults, secrets: SecretStore) {
        self.defaults = defaults
        self.secrets = secrets
    }

    public var userName: String? {
        get { defaults.string(forKey: Self.userNameKey) }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty { defaults.removeObject(forKey: Self.userNameKey) }
            else { defaults.set(trimmed, forKey: Self.userNameKey) }
        }
    }

    public var voice: VoiceChoice {
        get { defaults.string(forKey: "voice").flatMap(VoiceChoice.init(rawValue:)) ?? .dfki }
        set { defaults.set(newValue.rawValue, forKey: "voice") }
    }

    public var speed: VoiceSpeed {
        get { defaults.string(forKey: "speed").flatMap(VoiceSpeed.init(rawValue:)) ?? .normal }
        set { defaults.set(newValue.rawValue, forKey: "speed") }
    }

    public var voiceMode: VoiceMode {
        get { defaults.string(forKey: "voiceMode").flatMap(VoiceMode.init(rawValue:)) ?? .balanced }
        set { defaults.set(newValue.rawValue, forKey: "voiceMode") }
    }

    /// 0.2 ... 1.0, applied on top of the voice mode.
    public var speechVolume: Double {
        get { min(1, max(0.2, defaults.object(forKey: "speechVolume") as? Double ?? 1)) }
        set { defaults.set(min(1, max(0.2, newValue)), forKey: "speechVolume") }
    }

    public var whisperModel: WhisperModel {
        get { defaults.string(forKey: "whisperModel").flatMap(WhisperModel.init(rawValue:)) ?? .turbo }
        set { defaults.set(newValue.rawValue, forKey: "whisperModel") }
    }

    public var listenOnLaunch: Bool {
        get { defaults.object(forKey: "listenOnLaunch") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "listenOnLaunch") }
    }

    /// Apple's voice processing (echo cancellation + noise suppression) on the microphone. Experimental, off by default.
    public var noiseReduction: Bool {
        get { defaults.object(forKey: "noiseReduction") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "noiseReduction") }
    }

    /// Wake with the small local "Hey Atlas" model instead of running Whisper on every sound. Experimental.
    public var heyAtlasModel: Bool {
        get { defaults.object(forKey: "heyAtlasModel") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "heyAtlasModel") }
    }

    /// Read the morning briefing by itself once a day (05:00–12:00) at launch or wake.
    public var morningBriefing: Bool {
        get { defaults.object(forKey: "morningBriefing") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "morningBriefing") }
    }

    /// How long ATLAS keeps listening for a follow-up after answering (4–60 seconds).
    public var conversationSeconds: Int {
        get { min(60, max(4, defaults.object(forKey: "conversationSeconds") as? Int ?? 8)) }
        set { defaults.set(min(60, max(4, newValue)), forKey: "conversationSeconds") }
    }

    public var lastBriefingDay: String? {
        get { defaults.string(forKey: "lastBriefingDay") }
        set { defaults.set(newValue, forKey: "lastBriefingDay") }
    }

    public var apiKey: String? { secrets.read() }
    public var hasKey: Bool { !(apiKey ?? "").isEmpty }

    public func saveKey(_ raw: String) throws {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AtlasError.missingKey }
        try secrets.write(key)
    }

    public func removeKey() throws {
        try secrets.delete()
    }
}

/// Voice processing is tried once per session; if this microphone cannot start with it, ATLAS goes back to plain input.
public struct VoiceProcessingPolicy {
    public static let failureNotice = "Gürültü engelleme bu mikrofonla açılamadı, normal dinlemeye döndüm."
    private let enabled: Bool
    private var broken = false

    public init(enabled: Bool) { self.enabled = enabled }

    public var shouldEnable: Bool { enabled && !broken }
    public var notice: String? { broken ? Self.failureNotice : nil }

    public mutating func failed() { broken = true }
}
