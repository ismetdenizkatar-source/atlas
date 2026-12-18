import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ChatMessage: Equatable, Codable {
    public enum Role: String, Codable { case user, assistant }
    public let role: Role
    public let text: String
    public init(role: Role, text: String) { self.role = role; self.text = text }
}

public struct ClaudeReply: Equatable {
    public let text: String
    public let inputTokens: Int
    public let outputTokens: Int
    public init(text: String, inputTokens: Int, outputTokens: Int) {
        self.text = text; self.inputTokens = inputTokens; self.outputTokens = outputTokens
    }
}

public final class ClaudeClient {
    public init(apiKey: String, transport: HTTPTransport, model: String = "claude-haiku-5-5") {}
    public func send(system: String, messages: [ChatMessage], maxTokens: Int) async throws -> ClaudeReply {
        ClaudeReply(text: "", inputTokens: 0, outputTokens: 0)
    }
    public func validateKey() async throws {}
}
