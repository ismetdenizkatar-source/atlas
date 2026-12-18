import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

func bodyJSON(_ request: URLRequest?) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request?.httpBody)) as? [String: Any])
}

final class ToolUseClientTests: XCTestCase {
    func testIntegersEncodeWithoutFraction() throws {
        let data = try JSONEncoder().encode(JSONValue.object(["max_tokens": 1500, "x": .number(0.5)]))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("1500"))
        XCTAssertFalse(text.contains("1500.0"))
        XCTAssertTrue(text.contains("0.5"))
    }

    func testRoundTripPreservesUnknownBlocks() throws {
        let raw = #"{"type":"web_search_tool_result","tool_use_id":"srv_1","content":[{"type":"web_search_result","url":"https://a.b","title":"T","encrypted_content":"EqZ9+/==","page_age":null}],"n":1,"ok":true}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(value, again)
        XCTAssertEqual(value["content"]?.arrayValue?.first?["encrypted_content"]?.stringValue, "EqZ9+/==")
        XCTAssertEqual(value["n"], .number(1))
        XCTAssertEqual(value["ok"], .bool(true))
    }

    func testCompleteSendsToolsAndChoice() async throws {
        let transport = FakeTransport()
        let client = ClaudeClient(apiKey: "k", transport: transport)
        let tool: JSONValue = ["name": "uygulama_ac", "description": "d", "input_schema": ["type": "object"]]
        _ = try await client.complete(system: "s", messages: [["role": "user", "content": "selam"]], tools: [tool],
                                      toolChoiceNone: true, model: "claude-sonnet-5-5", maxTokens: 400)
        let body = try bodyJSON(transport.requests.first)
        XCTAssertEqual(body["model"] as? String, "claude-sonnet-5-5")
        XCTAssertEqual(body["max_tokens"] as? Int, 400)
        XCTAssertEqual((body["tools"] as? [[String: Any]])?.first?["name"] as? String, "uygulama_ac")
        XCTAssertEqual((body["tool_choice"] as? [String: Any])?["type"] as? String, "none")
    }

    func testCompleteParsesToolUse() async throws {
        let response = #"{"content":[{"type":"text","text":"Açıyorum."},{"type":"tool_use","id":"tu_1","name":"uygulama_ac","input":{"ad":"Takvim"}}],"stop_reason":"tool_use","usage":{"input_tokens":5,"output_tokens":7}}"#
        let client = ClaudeClient(apiKey: "k", transport: FakeTransport([(200, response)]))
        let turn = try await client.complete(system: "", messages: [], tools: [], maxTokens: 10)
        XCTAssertEqual(turn.text, "Açıyorum.")
        XCTAssertEqual(turn.toolUses, [ToolUse(id: "tu_1", name: "uygulama_ac", input: ["ad": "Takvim"])])
        XCTAssertEqual(turn.stopReason, "tool_use")
        XCTAssertEqual(turn.content.count, 2)
        XCTAssertEqual(turn.outputTokens, 7)
    }

    func testServerToolUseIsNotClientToolUse() async throws {
        let response = #"{"content":[{"type":"server_tool_use","id":"srv_1","name":"web_search","input":{"query":"hava"}},{"type":"text","text":"Güneşli."}],"stop_reason":"end_turn"}"#
        let client = ClaudeClient(apiKey: "k", transport: FakeTransport([(200, response)]))
        let turn = try await client.complete(system: "", messages: [], tools: [], maxTokens: 10)
        XCTAssertTrue(turn.toolUses.isEmpty)
        XCTAssertEqual(turn.text, "Güneşli.")
    }
}
