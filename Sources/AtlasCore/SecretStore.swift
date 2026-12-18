import Foundation

public protocol SecretStore {
    func read() -> String?
    func write(_ value: String) throws
    func delete() throws
}

public final class MemorySecretStore: SecretStore {
    public init() {}
    public func read() -> String? { nil }
    public func write(_ value: String) throws {}
    public func delete() throws {}
}
