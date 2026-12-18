import Foundation

/// One text conversation with Claude: input rules, history window, one request at a time.
@MainActor
public final class Conversation {
    public enum InputCheck: Equatable { case ok(String), ignore, looksLikeKey, tooLong }

    public nonisolated static let maxCharacters = 12_000
    public nonisolated static let historyMessages = 20 // 10 user/assistant pairs
    public nonisolated static let maxTokens = 1500
    public nonisolated static let spokenMaxTokens = 400
    public nonisolated static let looksLikeKeyMessage = "API anahtarını sohbete yazma. Ayarlar'a yapıştır."
    public nonisolated static let tooLongMessage = "Mesaj çok uzun. Daha kısa parçalar hâlinde gönder."

    public private(set) var history: [ChatMessage] = []
    public private(set) var isWaiting = false

    private let client: ClaudeClient
    private let userName: String?

    public init(client: ClaudeClient, userName: String?) {
        self.client = client
        self.userName = userName
    }

    public nonisolated static func check(_ raw: String) -> InputCheck {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .ignore }
        if text.contains("sk-ant-") { return .looksLikeKey }
        if text.count > maxCharacters { return .tooLong }
        return .ok(text)
    }

    /// Returns ATLAS's reply. Returns "" without sending when a request is already in flight.
    public func send(_ text: String, spoken: Bool = false) async throws -> String {
        guard !isWaiting else { return "" }
        isWaiting = true
        defer { isWaiting = false }

        let user = ChatMessage(role: .user, text: text)
        let window = Array(history.suffix(Self.historyMessages)) + [user]
        let system = Persona.systemPrompt(userName: userName, now: Date(), timeZone: .current, spoken: spoken)
        let reply = try await client.send(system: system, messages: window,
                                          maxTokens: spoken ? Self.spokenMaxTokens : Self.maxTokens)

        history.append(user)
        history.append(ChatMessage(role: .assistant, text: reply.text))
        return reply.text
    }

    public func reset() {
        history.removeAll()
    }
}
