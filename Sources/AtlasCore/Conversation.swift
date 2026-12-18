import Foundation

/// One text conversation with Claude: input rules, history window, one request at a time.
@MainActor
public final class Conversation {
    public enum InputCheck: Equatable { case ok(String), ignore, looksLikeKey, tooLong }

    public nonisolated static let maxCharacters = 12_000
    public nonisolated static let historyMessages = 20 // 10 user/assistant pairs
    public nonisolated static let maxTokens = 1500
    public nonisolated static let spokenMaxTokens = 1024
    public nonisolated static let looksLikeKeyMessage = "API anahtarını sohbete yazma. Ayarlar'a yapıştır."
    public nonisolated static let tooLongMessage = "Mesaj çok uzun. Daha kısa parçalar hâlinde gönder."

    public private(set) var history: [ChatMessage] = []
    public private(set) var isWaiting = false

    public nonisolated static let maxToolCalls = 6
    public nonisolated static let maxRequestsPerTurn = 10
    public nonisolated static let expertModel = "claude-sonnet-5-5"
    public nonisolated static let toolLimitMessage = "Bu istekte araç sınırına ulaşıldı."

    private let client: ClaudeClient
    private let userName: String?
    private let tools: ToolExecutor?
    private let onToolUse: ((String, String) -> Void)?

    public init(client: ClaudeClient, userName: String?, tools: ToolExecutor? = nil,
                onToolUse: ((String, String) -> Void)? = nil) {
        self.client = client
        self.userName = userName
        self.tools = tools
        self.onToolUse = onToolUse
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
        let maxTokens = spoken ? Self.spokenMaxTokens : Self.maxTokens

        let reply: String
        var actions: [String] = []
        if let tools {
            (reply, actions) = try await runWithTools(window, system: system, maxTokens: maxTokens, executor: tools)
        } else {
            reply = try await client.send(system: system, messages: window, maxTokens: maxTokens).text
        }

        // The tool calls themselves are not kept, so record what was done; otherwise ATLAS later "forgets" its own actions.
        history.append(user)
        history.append(ChatMessage(role: .assistant, text: (actions + [reply]).joined(separator: "\n")))
        return reply
    }

    /// The tool loop. Assistant blocks are sent back exactly as received; only the final text enters history.
    private func runWithTools(_ window: [ChatMessage], system: String, maxTokens: Int, executor: ToolExecutor) async throws -> (String, [String]) {
        var messages: [JSONValue] = window.map { ["role": .string($0.role.rawValue), "content": .string($0.text)] }
        var model: String?
        var includeExpert = true
        var forceNoTools = false
        var calls = 0
        var actions: [String] = []
        var outcomes: [String] = []
        var earlierText: [String] = []

        for _ in 0..<Self.maxRequestsPerTurn {
            let turn = try await client.complete(
                system: system, messages: messages,
                tools: ToolCatalog.definitions(timeZone: .current, includeExpert: includeExpert),
                toolChoiceNone: forceNoTools, model: model, maxTokens: maxTokens)
            forceNoTools = false

            if turn.stopReason == "pause_turn" {
                messages.append(["role": "assistant", "content": .array(turn.content)])
                continue
            }
            guard turn.stopReason == "tool_use", !turn.toolUses.isEmpty else {
                // A final turn can come back empty after tools ran; fall back to what was already said or done.
                for candidate in [turn.text, earlierText.joined(separator: " "), outcomes.joined(separator: " ")] {
                    let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return (trimmed == candidate ? candidate : trimmed, actions) }
                }
                throw AtlasError.emptyReply
            }
            if !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { earlierText.append(turn.text) }

            messages.append(["role": "assistant", "content": .array(turn.content)])
            var results: [JSONValue] = []
            for use in turn.toolUses {
                let outcome: ToolOutcome
                if use.name == ToolCatalog.expertTool {
                    model = Self.expertModel
                    includeExpert = false
                    outcome = .ok("Uzman modele geçildi.")
                } else if !ToolCatalog.names.contains(use.name) {
                    outcome = .error("Bilinmeyen araç: \(use.name)")
                } else if calls >= Self.maxToolCalls {
                    outcome = .error(Self.toolLimitMessage)
                    forceNoTools = true
                } else {
                    calls += 1
                    outcome = await executor.run(use.name, input: use.input)
                    onToolUse?(use.name, outcome.text)
                    actions.append("[İşlem: \(use.name) → \(outcome.isError ? "HATA: " : "")\(outcome.text)]")
                    outcomes.append(outcome.text)
                }
                results.append([
                    "type": "tool_result",
                    "tool_use_id": .string(use.id),
                    "content": .string(outcome.text),
                    "is_error": .bool(outcome.isError),
                ])
            }
            messages.append(["role": "user", "content": .array(results)])
        }
        throw AtlasError.emptyReply
    }

    public func reset() {
        history.removeAll()
    }
}
