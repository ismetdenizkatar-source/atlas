import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

func sse(_ events: [String]) -> String {
    events.map { "event: x\ndata: \($0)\n" }.joined(separator: "\n")
}

func sseText(_ pieces: [String], stop: String = "end_turn") -> String {
    var events = [#"{"type":"message_start","message":{"usage":{"input_tokens":7,"output_tokens":1}}}"#,
                  #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#]
    for piece in pieces {
        let escaped = piece.replacingOccurrences(of: "\"", with: "\\\"")
        events.append(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#(escaped)"}}"#)
    }
    events += [#"{"type":"content_block_stop","index":0}"#,
               #"{"type":"message_delta","delta":{"stop_reason":"\#(stop)"},"usage":{"output_tokens":9}}"#,
               #"{"type":"message_stop"}"#]
    return sse(events)
}

final class SentenceSplitterTests: XCTestCase {
    func testEmitsCompleteSentencesOnly() {
        var splitter = SentenceSplitter()
        XCTAssertEqual(splitter.feed("Merhaba Deniz. Bugün"), ["Merhaba Deniz."])
        XCTAssertEqual(splitter.feed(" hava güzel! Sonra"), ["Bugün hava güzel!"])
        XCTAssertEqual(splitter.feed(" görüşürüz"), [])
        XCTAssertEqual(splitter.consumed, "Merhaba Deniz. Bugün hava güzel!".count)
    }

    func testDoesNotSplitDecimalsOrNeedLookahead() {
        var splitter = SentenceSplitter()
        XCTAssertEqual(splitter.feed("Hava 3.5 derece."), [])
        XCTAssertEqual(splitter.feed(" Üşüme."), ["Hava 3.5 derece."])
    }

    func testNewlineEndsASentence() {
        var splitter = SentenceSplitter()
        XCTAssertEqual(splitter.feed("Birinci satır\nİkinci"), ["Birinci satır"])
    }
}

@MainActor
final class StreamingClientTests: XCTestCase {
    func testStreamedTextIsDeliveredAndTurnRebuilt() async throws {
        let transport = FakeTransport([(200, sseText(["Merhaba ", "Deniz."]))])
        let client = ClaudeClient(apiKey: "k", transport: transport)
        let box = DeltaBox()
        let turn = try await client.complete(system: "s", messages: [["role": "user", "content": "selam"]], tools: [],
                                             maxTokens: 100, onText: { box.items.append($0) })
        XCTAssertEqual(box.items, ["Merhaba ", "Deniz."])
        XCTAssertEqual(turn.text, "Merhaba Deniz.")
        XCTAssertEqual(turn.stopReason, "end_turn")
        XCTAssertEqual(turn.content, [["type": "text", "text": "Merhaba Deniz."]])
        XCTAssertEqual(turn.inputTokens, 7)
        XCTAssertEqual(turn.outputTokens, 9)
        let body = try bodyJSON(transport.requests.first)
        XCTAssertEqual(body["stream"] as? Bool, true)
    }

    func testStreamedToolUseInputIsAssembled() async throws {
        let events = [
            #"{"type":"message_start","message":{"usage":{"input_tokens":1}}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"tu_1","name":"muzik","input":{}}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"islem\":"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"\"duraklat\"}"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"server_tool_use","id":"st_1","name":"web_search","input":{}}}"#,
            #"{"type":"content_block_stop","index":1}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":4}}"#,
        ]
        let transport = FakeTransport([(200, sse(events))])
        let client = ClaudeClient(apiKey: "k", transport: transport)
        let turn = try await client.complete(system: "s", messages: [], tools: [], maxTokens: 100, onText: { _ in })
        XCTAssertEqual(turn.toolUses, [ToolUse(id: "tu_1", name: "muzik", input: ["islem": "duraklat"])])
        XCTAssertEqual(turn.content[1], ["type": "server_tool_use", "id": "st_1", "name": "web_search", "input": [:]])
        XCTAssertEqual(turn.stopReason, "tool_use")
    }

    func testStreamErrorEventThrows() async {
        let events = [#"{"type":"message_start","message":{"usage":{"input_tokens":1}}}"#,
                      #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#]
        let client = ClaudeClient(apiKey: "k", transport: FakeTransport([(200, sse(events))]))
        do {
            _ = try await client.complete(system: "s", messages: [], tools: [], maxTokens: 10, onText: { _ in })
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? AtlasError, .overloaded)
        }
    }

    func testHTTPErrorWhileStreamingThrows() async {
        let client = ClaudeClient(apiKey: "k", transport: FakeTransport([(401, #"{"error":{"type":"authentication_error"}}"#)]))
        do {
            _ = try await client.complete(system: "s", messages: [], tools: [], maxTokens: 10, onText: { _ in })
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? AtlasError, .invalidKey)
        }
    }
}

@MainActor
final class DeltaBox { var items: [String] = [] }

final class StreamedSpeechTests: XCTestCase {
    func testSpeaksUpToTheBudgetThenPointsToTheScreen() {
        let long = String(repeating: "haber ", count: 100) + "bitti."
        var speech = StreamedSpeech(request: "haberler")
        XCTAssertEqual(speech.accept("İşte bugünün haberleri."), "İşte bugünün haberleri.")
        XCTAssertEqual(speech.accept(long), long)
        XCTAssertNil(speech.accept(long))
        XCTAssertEqual(speech.remainder(for: "İşte bugünün haberleri. \(long) \(long)"), SpeechText.moreOnScreen)
    }

    func testRemainderIsTheUnstreamedTail() {
        var speech = StreamedSpeech(request: "saat kaç")
        XCTAssertEqual(speech.accept("Saat beş."), "Saat beş.")
        XCTAssertEqual(speech.remainder(for: "Saat beş. Akşam oluyor"), "Akşam oluyor")
    }

    func testNothingStreamedSpeaksTheUsualShortReply() {
        let speech = StreamedSpeech(request: "selam")
        XCTAssertEqual(speech.remainder(for: "Selam!"), "Selam!")
    }

    func testNewTurnDoesNotRepeatEarlierTurnSpeech() {
        var speech = StreamedSpeech(request: "hava nasıl")
        XCTAssertEqual(speech.accept("Bakıyorum."), "Bakıyorum.")
        speech.turnStarted()
        XCTAssertEqual(speech.accept("Hava güneşli."), "Hava güneşli.")
        XCTAssertEqual(speech.remainder(for: "Hava güneşli."), "")
    }

    func testChangedReplyIsSpokenInFull() {
        var speech = StreamedSpeech(request: "müziği durdur")
        XCTAssertEqual(speech.accept("Peki."), "Peki.")
        XCTAssertEqual(speech.remainder(for: "İşlemin gerçekleştiğini doğrulayamadım."), "İşlemin gerçekleştiğini doğrulayamadım.")
    }
}

@MainActor
final class ConversationStreamingTests: XCTestCase {
    func testFinalTextIsStreamedSentenceBySentence() async throws {
        let transport = FakeTransport([(200, sseText(["İyiyim. Sen", " nasılsın? Ben", " buradayım."]))])
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil, tools: FakeExecutor())
        var events: [StreamEvent] = []
        let reply = try await conversation.sendStreaming("nasılsın", voiceStatus: nil) { events.append($0) }
        XCTAssertEqual(reply, "İyiyim. Sen nasılsın? Ben buradayım.")
        XCTAssertEqual(events, [.turnStarted, .sentence("İyiyim."), .sentence("Sen nasılsın?")])
    }

    func testUnverifiedActionClaimIsNotStreamed() async throws {
        let transport = FakeTransport([(200, sseText(["Müziği durdurdum. Başka?"]))])
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil, tools: FakeExecutor())
        var events: [StreamEvent] = []
        let reply = try await conversation.sendStreaming("bir şey yap", voiceStatus: nil) { events.append($0) }
        XCTAssertEqual(reply, "İşlemin gerçekleştiğini doğrulayamadım.")
        XCTAssertEqual(events, [.turnStarted])
    }
}

@MainActor
final class VoiceLoopStreamingTests: XCTestCase {
    func testSentencesAreSpokenOnceWhileReplyIsBuilt() async {
        let speaker = FakeSpeaker()
        var events: [VoiceEvent] = []
        let loop = VoiceLoop(listener: FakeListener([nil]), speaker: speaker, respond: { _ in "kullanılmamalı" },
                             onEvent: { events.append($0) })
        loop.respondStreaming = { _, sink in
            sink(.turnStarted)
            sink(.sentence("İyiyim."))
            sink(.sentence("Sen nasılsın?"))
            return "İyiyim. Sen nasılsın? Ben buradayım."
        }
        await loop.runConversation(firstCommand: "nasılsın")
        XCTAssertEqual(speaker.spoken, ["İyiyim.", "Sen nasılsın?", "Ben buradayım."])
        XCTAssertTrue(events.contains(.replied("İyiyim. Sen nasılsın? Ben buradayım.")))
    }

    func testInterruptDropsQueuedSentencesAndTail() async {
        let speaker = FakeSpeaker()
        let loop = VoiceLoop(listener: FakeListener([nil]), speaker: speaker, respond: { _ in "" }, onEvent: { _ in })
        loop.respondStreaming = { [unowned loop] _, sink in
            sink(.turnStarted)
            loop.interruptSpeech()
            sink(.sentence("Bunu söyleme."))
            return "Bunu söyleme. Bunu da."
        }
        await loop.runConversation(firstCommand: "anlat")
        XCTAssertEqual(speaker.spoken, [])
        XCTAssertTrue(speaker.stopped)
    }
}
