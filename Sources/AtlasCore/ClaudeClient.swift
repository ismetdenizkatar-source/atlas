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

public struct ToolUse: Equatable {
    public let id: String
    public let name: String
    public let input: JSONValue
    public init(id: String, name: String, input: JSONValue) { self.id = id; self.name = name; self.input = input }
}

/// One assistant response with its raw content blocks (sent back unchanged within a turn).
public struct AssistantTurn: Equatable {
    public let content: [JSONValue]
    public let text: String
    public let toolUses: [ToolUse]
    public let stopReason: String
    public let inputTokens: Int
    public let outputTokens: Int
}

/// Claude Messages API client. Tool-use requests can stream their text as it is written.
public final class ClaudeClient {
    static let base = URL(string: "https://api.anthropic.com/v1/")!

    private let apiKey: String
    private let transport: HTTPTransport
    public let model: String

    public init(apiKey: String, transport: HTTPTransport, model: String = "claude-haiku-5-5") {
        self.apiKey = apiKey
        self.transport = transport
        self.model = model
    }

    public func send(system: String, messages: [ChatMessage], maxTokens: Int, effort: String? = nil) async throws -> ClaudeReply {
        var request = makeRequest(path: "messages", method: "POST")
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": messages.map { ["role": $0.role.rawValue, "content": $0.text] },
        ]
        if let effort { body["output_config"] = ["effort": effort] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await perform(request)

        let decoded: Response
        do { decoded = try JSONDecoder().decode(Response.self, from: data) } catch { throw AtlasError.emptyReply }
        let text = decoded.content.filter { $0.type == "text" }.compactMap(\.text).joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AtlasError.emptyReply }
        return ClaudeReply(text: text, inputTokens: decoded.usage?.input_tokens ?? 0, outputTokens: decoded.usage?.output_tokens ?? 0)
    }

    /// Tool-use request with raw content blocks. `model` nil uses the client's default.
    public func complete(system: String, messages: [JSONValue], tools: [JSONValue], toolChoiceNone: Bool = false,
                         model: String? = nil, maxTokens: Int, effort: String? = nil,
                         onText: (@MainActor (String) -> Void)? = nil) async throws -> AssistantTurn {
        var request = makeRequest(path: "messages", method: "POST")
        var body: [String: JSONValue] = [
            "model": .string(model ?? self.model),
            "max_tokens": .number(Double(maxTokens)),
            "system": Self.systemValue(system),
            "messages": .array(messages),
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools)
            if toolChoiceNone { body["tool_choice"] = ["type": "none"] }
        }
        if let effort { body["output_config"] = ["effort": .string(effort)] }
        // Sorted keys keep the request prefix byte-identical, otherwise the prompt cache never matches.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let onText {
            body["stream"] = .bool(true)
            request.httpBody = try encoder.encode(JSONValue.object(body))
            return try await stream(request, onText: onText)
        }
        request.httpBody = try encoder.encode(JSONValue.object(body))
        let data = try await perform(request)

        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              let content = root["content"]?.arrayValue else { throw AtlasError.emptyReply }
        return Self.assistantTurn(
            content: content,
            stopReason: root["stop_reason"]?.stringValue ?? "",
            inputTokens: Int(root["usage"]?["input_tokens"]?.doubleValue ?? 0),
            outputTokens: Int(root["usage"]?["output_tokens"]?.doubleValue ?? 0))
    }

    /// Tools and the fixed instructions are the same on every request: Claude keeps them cached for five minutes
    /// and starts answering sooner. Everything from the clock line on changes and stays outside the cache.
    static func systemValue(_ system: String) -> JSONValue {
        guard let marker = system.range(of: Persona.changingPart), marker.lowerBound > system.startIndex else { return .string(system) }
        return [["type": "text", "text": .string(String(system[..<marker.lowerBound])), "cache_control": ["type": "ephemeral"]],
                ["type": "text", "text": .string(String(system[marker.lowerBound...]))]]
    }

    static func assistantTurn(content: [JSONValue], stopReason: String, inputTokens: Int, outputTokens: Int) -> AssistantTurn {
        let text = content.filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }.joined()
        let toolUses: [ToolUse] = content.compactMap { block in
            guard block["type"]?.stringValue == "tool_use",
                  let id = block["id"]?.stringValue,
                  let name = block["name"]?.stringValue else { return nil }
            return ToolUse(id: id, name: name, input: block["input"] ?? [:])
        }
        return AssistantTurn(content: content, text: text, toolUses: toolUses, stopReason: stopReason,
                             inputTokens: inputTokens, outputTokens: outputTokens)
    }

    /// Server-sent events: text reaches `onText` as it is written; the full turn is rebuilt at the end.
    private func stream(_ request: URLRequest, onText: @MainActor (String) -> Void) async throws -> AssistantTurn {
        var accumulator = SSEAccumulator()
        do {
            let (response, lines) = try await transport.lines(request)
            guard (200...299).contains(response.statusCode) else {
                var body = ""
                for try await line in lines { body += line + "\n" }
                throw AtlasError.from(status: response.statusCode, body: Data(body.utf8))
            }
            for try await line in lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard let event = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) else { continue }
                if let text = try accumulator.handle(event), !text.isEmpty { await onText(text) }
            }
        } catch let error as URLError {
            throw AtlasError.from(urlError: error)
        }
        let turn = accumulator.turn()
        guard !turn.content.isEmpty else { throw AtlasError.emptyReply }
        return turn
    }

    /// Checks the key with a free model lookup (no tokens are spent).
    public func validateKey() async throws {
        _ = try await perform(makeRequest(path: "models/\(model)", method: "GET"))
    }

    private func makeRequest(path: String, method: String) -> URLRequest {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        return request
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as URLError {
            throw AtlasError.from(urlError: error)
        }
        guard (200...299).contains(response.statusCode) else {
            throw AtlasError.from(status: response.statusCode, body: data)
        }
        return data
    }

    private struct Response: Decodable {
        struct Block: Decodable { let type: String; let text: String? }
        struct Usage: Decodable { let input_tokens: Int?; let output_tokens: Int? }
        let content: [Block]
        let usage: Usage?
    }
}
