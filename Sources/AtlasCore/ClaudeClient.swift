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

/// Minimal Claude Messages API client (text only, no streaming yet).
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

    public func send(system: String, messages: [ChatMessage], maxTokens: Int) async throws -> ClaudeReply {
        var request = makeRequest(path: "messages", method: "POST")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": messages.map { ["role": $0.role.rawValue, "content": $0.text] },
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await perform(request)

        let decoded: Response
        do { decoded = try JSONDecoder().decode(Response.self, from: data) } catch { throw AtlasError.emptyReply }
        let text = decoded.content.filter { $0.type == "text" }.compactMap(\.text).joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AtlasError.emptyReply }
        return ClaudeReply(text: text, inputTokens: decoded.usage?.input_tokens ?? 0, outputTokens: decoded.usage?.output_tokens ?? 0)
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
