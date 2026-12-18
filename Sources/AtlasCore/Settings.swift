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

    public var whisperModel: WhisperModel {
        get { defaults.string(forKey: "whisperModel").flatMap(WhisperModel.init(rawValue:)) ?? .turbo }
        set { defaults.set(newValue.rawValue, forKey: "whisperModel") }
    }

    public var listenOnLaunch: Bool {
        get { defaults.object(forKey: "listenOnLaunch") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "listenOnLaunch") }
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
