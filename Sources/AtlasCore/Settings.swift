import Foundation

public final class Settings {
    public init(defaults: UserDefaults, secrets: SecretStore) {}
    public var userName: String? { get { "x" } set {} }
    public var apiKey: String? { "x" }
    public var hasKey: Bool { false }
    public func saveKey(_ raw: String) throws {}
    public func removeKey() throws {}
}
