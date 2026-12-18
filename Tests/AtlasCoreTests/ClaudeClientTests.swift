import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    var requests: [URLRequest] = []
    var responses: [(Int, String)]
    var error: Error?

    init(_ responses: [(Int, String)] = [], error: Error? = nil) {
        self.responses = responses
        self.error = error
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let error { throw error }
        let (status, body) = responses.isEmpty ? (200, okBody("tamam")) : responses.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

func okBody(_ text: String, input: Int = 12, output: Int = 3) -> String {
    #"{"content":[{"type":"text","text":"\#(text)"}],"usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}"#
}

final class ClaudeClientTests: XCTestCase {
    func testRequestShape() async throws {
        let transport = FakeTransport()
        let client = ClaudeClient(apiKey: "sk-ant-test", transport: transport)
        _ = try await client.send(system: "Sen ATLAS'sın.", messages: [ChatMessage(role: .user, text: "Merhaba")], maxTokens: 1500)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-ant-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-haiku-5-5")
        XCTAssertEqual(body["max_tokens"] as? Int, 1500)
        XCTAssertEqual(body["system"] as? String, "Sen ATLAS'sın.")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["role"] as? String, "user")
        XCTAssertEqual(messages.first?["content"] as? String, "Merhaba")
    }

    func testParsesTextAndUsage() async throws {
        let client = ClaudeClient(apiKey: "k", transport: FakeTransport([(200, okBody("Selam!"))]))
        let reply = try await client.send(system: "", messages: [ChatMessage(role: .user, text: "a")], maxTokens: 10)
        XCTAssertEqual(reply, ClaudeReply(text: "Selam!", inputTokens: 12, outputTokens: 3))
    }

    func testNoTextBlocksThrowsEmptyReply() async {
        let body = #"{"content":[],"usage":{"input_tokens":1,"output_tokens":0}}"#
        let client = ClaudeClient(apiKey: "k", transport: FakeTransport([(200, body)]))
        do {
            _ = try await client.send(system: "", messages: [ChatMessage(role: .user, text: "a")], maxTokens: 10)
            XCTFail("expected emptyReply")
        } catch {
            XCTAssertEqual(error as? AtlasError, .emptyReply)
        }
    }

    func testErrorStatusMapped() async {
        let client = ClaudeClient(apiKey: "k", transport: FakeTransport([(401, "{}")]))
        do {
            _ = try await client.send(system: "", messages: [ChatMessage(role: .user, text: "a")], maxTokens: 10)
            XCTFail("expected invalidKey")
        } catch {
            XCTAssertEqual(error as? AtlasError, .invalidKey)
        }
    }

    func testTransportURLErrorMapped() async {
        let client = ClaudeClient(apiKey: "k", transport: FakeTransport(error: URLError(.notConnectedToInternet)))
        do {
            _ = try await client.send(system: "", messages: [ChatMessage(role: .user, text: "a")], maxTokens: 10)
            XCTFail("expected offline")
        } catch {
            XCTAssertEqual(error as? AtlasError, .offline)
        }
    }

    func testValidateKeyHitsModelsEndpoint() async throws {
        let transport = FakeTransport([(200, #"{"id":"claude-haiku-5-5"}"#)])
        let client = ClaudeClient(apiKey: "k", transport: transport)
        try await client.validateKey()
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/models/claude-haiku-5-5")
    }
}
