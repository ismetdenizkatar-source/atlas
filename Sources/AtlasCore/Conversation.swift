import Foundation

@MainActor
public final class Conversation {
    public enum InputCheck: Equatable { case ok(String), ignore, looksLikeKey, tooLong }

    public private(set) var history: [ChatMessage] = []
    public private(set) var isWaiting = false

    public init(client: ClaudeClient, userName: String?) {}

    public nonisolated static func check(_ raw: String) -> InputCheck { .ignore }
    public func send(_ text: String) async throws -> String { "" }
    public func reset() {}
}
