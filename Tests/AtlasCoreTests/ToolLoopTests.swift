import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

@MainActor
final class FakeExecutor: ToolExecutor {
    var calls: [(String, JSONValue)] = []
    var outcome: ToolOutcome = .ok("tamam")
    func run(_ name: String, input: JSONValue) async -> ToolOutcome {
        calls.append((name, input))
        return outcome
    }
}

func toolUseResponse(_ uses: [(String, String)], text: String = "") -> String {
    let blocks = uses.map { #"{"type":"tool_use","id":"\#($0.0)","name":"\#($0.1)","input":{}}"# }
    let textBlock = text.isEmpty ? "" : #"{"type":"text","text":"\#(text)"},"#
    return #"{"content":[\#(textBlock)\#(blocks.joined(separator: ","))],"stop_reason":"tool_use"}"#
}

func endResponse(_ text: String) -> String {
    #"{"content":[{"type":"text","text":"\#(text)"}],"stop_reason":"end_turn"}"#
}

@MainActor
final class ToolLoopTests: XCTestCase {
    private func make(_ responses: [String], executor: FakeExecutor? = nil,
                      reported: ((String, String) -> Void)? = nil) -> (Conversation, FakeTransport) {
        let transport = FakeTransport(responses.map { (200, $0) })
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil,
                                        tools: executor ?? FakeExecutor(), onToolUse: reported)
        return (conversation, transport)
    }

    func testNoToolsWhenExecutorMissing() async throws {
        let transport = FakeTransport()
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        _ = try await conversation.send("selam")
        XCTAssertNil(try bodyJSON(transport.requests.first)["tools"])
    }

    func testToolCallRoundTrip() async throws {
        let executor = FakeExecutor()
        executor.outcome = .ok("Takvim açıldı.")
        let (conversation, transport) = make([toolUseResponse([("tu_1", "uygulama_ac")]), endResponse("Takvimi açtım.")], executor: executor)
        let reply = try await conversation.send("takvimi aç")
        XCTAssertEqual(reply, "Takvimi açtım.")
        XCTAssertEqual(executor.calls.map(\.0), ["uygulama_ac"])
        XCTAssertEqual(transport.requests.count, 2)
        let second = try bodyJSON(transport.requests.last)
        let tools = try XCTUnwrap(second["tools"] as? [[String: Any]])
        XCTAssertTrue(tools.contains { $0["name"] as? String == "web_search" })
        let messages = try XCTUnwrap(second["messages"] as? [[String: Any]])
        let last = try XCTUnwrap(messages.last)
        XCTAssertEqual(last["role"] as? String, "user")
        let result = try XCTUnwrap((last["content"] as? [[String: Any]])?.first)
        XCTAssertEqual(result["type"] as? String, "tool_result")
        XCTAssertEqual(result["tool_use_id"] as? String, "tu_1")
        XCTAssertEqual(result["content"] as? String, "Takvim açıldı.")
        XCTAssertEqual(result["is_error"] as? Bool, false)
    }

    func testAssistantBlocksSentBackUnchanged() async throws {
        let first = #"{"content":[{"type":"server_tool_use","id":"srv_1","name":"web_search","input":{"query":"hava"}},{"type":"web_search_tool_result","tool_use_id":"srv_1","content":[{"type":"web_search_result","url":"https://a.b","title":"T","encrypted_content":"ENC=="}]},{"type":"tool_use","id":"tu_9","name":"not_al","input":{"metin":"x"}}],"stop_reason":"tool_use"}"#
        let (conversation, transport) = make([first, endResponse("Not aldım.")])
        _ = try await conversation.send("hava nasıl, not al")
        let messages = try XCTUnwrap(try bodyJSON(transport.requests.last)["messages"] as? [[String: Any]])
        let assistant = try XCTUnwrap(messages[messages.count - 2]["content"] as? [[String: Any]])
        let sent = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: assistant))
        let original = try JSONDecoder().decode(JSONValue.self, from: Data(first.utf8))["content"]
        XCTAssertEqual(sent, original)
    }

    func testPauseTurnContinues() async throws {
        let pause = #"{"content":[{"type":"server_tool_use","id":"srv_1","name":"web_search","input":{"query":"q"}}],"stop_reason":"pause_turn"}"#
        let (conversation, transport) = make([pause, endResponse("Buldum.")])
        let reply = try await conversation.send("ara")
        XCTAssertEqual(reply, "Buldum.")
        XCTAssertEqual(transport.requests.count, 2)
        let messages = try XCTUnwrap(try bodyJSON(transport.requests.last)["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.last?["role"] as? String, "assistant")
    }

    func testUnknownToolIsError() async throws {
        let executor = FakeExecutor()
        let (conversation, transport) = make([toolUseResponse([("tu_1", "roket_firlat")]), endResponse("Yapamam.")], executor: executor)
        _ = try await conversation.send("roket")
        XCTAssertTrue(executor.calls.isEmpty)
        let messages = try XCTUnwrap(try bodyJSON(transport.requests.last)["messages"] as? [[String: Any]])
        let result = try XCTUnwrap((messages.last?["content"] as? [[String: Any]])?.first)
        XCTAssertEqual(result["is_error"] as? Bool, true)
        XCTAssertTrue((result["content"] as? String ?? "").contains("roket_firlat"))
    }

    func testToolErrorFlag() async throws {
        let executor = FakeExecutor()
        executor.outcome = .error("Spotify açık değil.")
        let (conversation, transport) = make([toolUseResponse([("tu_1", "muzik")]), endResponse("Spotify açık değil.")], executor: executor)
        _ = try await conversation.send("müziği durdur")
        let messages = try XCTUnwrap(try bodyJSON(transport.requests.last)["messages"] as? [[String: Any]])
        let result = try XCTUnwrap((messages.last?["content"] as? [[String: Any]])?.first)
        XCTAssertEqual(result["is_error"] as? Bool, true)
    }

    func testSeventhCallRefused() async throws {
        let executor = FakeExecutor()
        let seven = (1...7).map { ("tu_\($0)", "not_al") }
        let (conversation, transport) = make([toolUseResponse(seven), endResponse("Bitti.")], executor: executor)
        let reply = try await conversation.send("çok iş")
        XCTAssertEqual(reply, "Bitti.")
        XCTAssertEqual(executor.calls.count, 6)
        let second = try bodyJSON(transport.requests.last)
        XCTAssertEqual((second["tool_choice"] as? [String: Any])?["type"] as? String, "none")
    }

    func testExpertSwitchesModel() async throws {
        let (conversation, transport) = make([toolUseResponse([("tu_1", "uzmana_sor")]), endResponse("Derin cevap.")])
        _ = try await conversation.send("zor soru")
        let first = try bodyJSON(transport.requests.first)
        let second = try bodyJSON(transport.requests.last)
        XCTAssertEqual(first["model"] as? String, "claude-haiku-5-5")
        XCTAssertEqual(second["model"] as? String, "claude-sonnet-5-5")
        let names = (second["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertFalse(names.contains("uzmana_sor"))
        XCTAssertTrue(((first["tools"] as? [[String: Any]]) ?? []).contains { $0["name"] as? String == "uzmana_sor" })
    }

    func testHistoryKeepsOnlyText() async throws {
        let (conversation, _) = make([toolUseResponse([("tu_1", "not_al")]), endResponse("Not aldım.")])
        _ = try await conversation.send("not al")
        XCTAssertEqual(conversation.history.count, 2)
        XCTAssertEqual(conversation.history[0], ChatMessage(role: .user, text: "not al"))
        XCTAssertTrue(conversation.history[1].text.hasSuffix("Not aldım."))
    }

    func testHistoryRecordsToolActions() async throws {
        let executor = FakeExecutor()
        executor.outcome = .ok("Müzik çalmaya başladı.")
        let (conversation, transport) = make([toolUseResponse([("tu_1", "muzik")]), endResponse("Çalıyor."), endResponse("Evet.")], executor: executor)
        _ = try await conversation.send("müzik aç")
        _ = try await conversation.send("açtın mı")
        let messages = try XCTUnwrap(try bodyJSON(transport.requests.last)["messages"] as? [[String: Any]])
        let previous = try XCTUnwrap(messages[1]["content"] as? String)
        XCTAssertTrue(previous.contains("[İşlem: muzik → Müzik çalmaya başladı.]"), previous)
        XCTAssertTrue(previous.hasSuffix("Çalıyor."))
    }

    func testOnToolUseReported() async throws {
        var reported: [String] = []
        let executor = FakeExecutor()
        executor.outcome = .ok("Not kaydedildi.")
        let (conversation, _) = make([toolUseResponse([("tu_1", "not_al")]), endResponse("Tamam.")], executor: executor,
                                     reported: { name, text in reported.append("\(name): \(text)") })
        _ = try await conversation.send("not al")
        XCTAssertEqual(reported, ["not_al: Not kaydedildi."])
    }

    func testEmptyFinalAfterToolsFallsBackToEarlierText() async throws {
        let executor = FakeExecutor()
        executor.outcome = .ok("Not kaydedildi: süt al")
        let (conversation, _) = make([toolUseResponse([("tu_1", "not_al")], text: "Hemen not alıyorum."), endResponse("")], executor: executor)
        let reply = try await conversation.send("süt al diye not al")
        XCTAssertEqual(reply, "Hemen not alıyorum.")
    }

    func testEmptyFinalAfterSilentToolsUsesOutcome() async throws {
        let executor = FakeExecutor()
        executor.outcome = .ok("Not kaydedildi: süt al")
        let (conversation, _) = make([toolUseResponse([("tu_1", "not_al")]), endResponse("")], executor: executor)
        let reply = try await conversation.send("süt al diye not al")
        XCTAssertEqual(reply, "Not kaydedildi: süt al")
    }
}
