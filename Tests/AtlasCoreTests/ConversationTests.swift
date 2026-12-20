import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class ConversationTests: XCTestCase {
    func testEmptyIgnored() {
        XCTAssertEqual(Conversation.check("   \n "), .ignore)
    }

    func testKeyBlocked() {
        XCTAssertEqual(Conversation.check("benim anahtarım sk-ant-api03-xyz"), .looksLikeKey)
    }

    func testTooLong() {
        XCTAssertEqual(Conversation.check(String(repeating: "a", count: 12001)), .tooLong)
        XCTAssertEqual(Conversation.check("  selam  "), .ok("selam"))
    }

    @MainActor
    func testHistoryTrimmedToTenPairs() async throws {
        let transport = FakeTransport()
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        for i in 1...12 { _ = try await conversation.send("mesaj \(i)") }
        _ = try await conversation.send("mesaj 13")

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(transport.requests.last?.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 21)
        XCTAssertEqual(messages.last?["content"] as? String, "mesaj 13")
        XCTAssertEqual(messages.first?["role"] as? String, "user")
    }

    @MainActor
    func testFailedSendDoesNotAppend() async {
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: FakeTransport([(529, "{}")])), userName: nil)
        do { _ = try await conversation.send("selam"); XCTFail("expected error") } catch {}
        XCTAssertTrue(conversation.history.isEmpty)
        XCTAssertFalse(conversation.isWaiting)
    }

    @MainActor
    func testConcurrentSendIgnored() async throws {
        let transport = SlowTransport()
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        async let first = conversation.send("bir")
        try await Task.sleep(nanoseconds: 50_000_000) // first send is now waiting inside the transport
        let second = try await conversation.send("iki")
        let firstReply = try await first
        XCTAssertEqual(second, "")
        XCTAssertEqual(firstReply, "tamam")
        XCTAssertEqual(transport.count, 1)
        XCTAssertEqual(conversation.history.count, 2)
    }

    func testPersonaContainsNameAndDate() {
        var components = DateComponents()
        components.year = 2026; components.month = 12; components.day = 18; components.hour = 21
        let tz = TimeZone(identifier: "Europe/Istanbul")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let date = calendar.date(from: components)!
        let prompt = Persona.systemPrompt(userName: "Deniz", now: date, timeZone: tz)
        XCTAssertTrue(prompt.contains("Deniz"))
        XCTAssertTrue(prompt.contains("18 Aralık 2026"))
        XCTAssertTrue(prompt.contains("ATLAS"))
    }
}

final class SlowTransport: HTTPTransport, @unchecked Sendable {
    var count = 0
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        count += 1
        try await Task.sleep(nanoseconds: 200_000_000)
        return (Data(okBody("tamam").utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

final class PersonaSpokenTests: XCTestCase {
    private let tz = TimeZone(identifier: "Europe/Istanbul")!

    func testPersonaHasEmotionalGuidance() {
        let prompt = Persona.systemPrompt(userName: nil, now: Date(), timeZone: tz)
        XCTAssertTrue(prompt.contains("ruh hali"))
        XCTAssertTrue(prompt.contains("112"))
    }

    func testSpokenPersonaForbidsMarkdown() {
        XCTAssertTrue(Persona.systemPrompt(userName: nil, now: Date(), timeZone: tz, spoken: true).contains("Markdown"))
        XCTAssertFalse(Persona.systemPrompt(userName: nil, now: Date(), timeZone: tz, spoken: false).contains("Markdown"))
    }

    @MainActor
    func testSpokenAndWrittenTurnTokenLimits() async throws {
        let transport = FakeTransport()
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        _ = try await conversation.send("merhaba", spoken: true)
        _ = try await conversation.send("yazılı")
        let bodies = try transport.requests.map { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap($0.httpBody)) as? [String: Any]) }
        XCTAssertEqual(bodies[0]["max_tokens"] as? Int, 2500)
        XCTAssertTrue((bodies[0]["system"] as? String ?? "").contains("Markdown"))
        XCTAssertEqual(bodies[1]["max_tokens"] as? Int, 3000)
    }
}

final class PersonaSelfKnowledgeTests: XCTestCase {
    func testPersonaKnowsItsOwnSettings() {
        let prompt = Persona.systemPrompt(userName: "Deniz", now: Date(), timeZone: .current)
        for needle in ["⌥Space", "Dinleme Modu", "Ayarlar", "Sesi Kur", "Hız", "kullanıcının kendi stüdyosu"] {
            XCTAssertTrue(prompt.contains(needle), needle)
        }
        XCTAssertFalse(prompt.contains("destek"))
    }
}

final class PersonaToolsTests: XCTestCase {
    func testPersonaMentionsToolsAndHonesty() {
        let prompt = Persona.systemPrompt(userName: nil, now: Date(), timeZone: .current)
        XCTAssertTrue(prompt.contains("araç"))
        XCTAssertTrue(prompt.contains("başarısız"))
        XCTAssertTrue(prompt.contains("uzmana_sor"))
        XCTAssertFalse(prompt.contains("uygulama açmak, müzik"))
    }
}

extension ConversationTests {
    @MainActor
    func testTypedHearingQuestionUsesLocalState() async throws {
        let transport = FakeTransport()
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        let state = "Mikrofondan veri gelmiyor."
        let reply = try await conversation.send("Atlas beni duyuyor musun?", voiceStatus: state)
        XCTAssertTrue(reply.contains("yazıyla"))
        XCTAssertTrue(reply.contains(state))
        let followUp = try await conversation.send("dinleme modun çalışmıyor sanırım", voiceStatus: state)
        XCTAssertEqual(followUp, state)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    @MainActor
    func testSpokenHearingQuestionUsesSource() async throws {
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: FakeTransport()), userName: nil)
        let reply = try await conversation.send("Beni duyuyor musun?", spoken: true, voiceStatus: "Mikrofon sinyali var.")
        XCTAssertTrue(reply.contains("mikrofon üzerinden"))
        XCTAssertFalse(reply.contains("yazıyla"))
    }
}

extension ConversationTests {
    @MainActor
    func testWhisperQuestionUsesLiveStatusLocally() async throws {
        let transport = FakeTransport()
        let c = Conversation(client: ClaudeClient(apiKey:"k",transport:transport),userName:nil)
        for state in ["Yerel Whisper etkin ve mikrofon sinyali geliyor.", "Whisper kurulu, şu anda Apple Speech etkin."] {
            for question in ["Yerel Whisper'ın çalışıyor sanırım.", "Atlas, Whisper kurulu mu?", "Yerel Whisper etkin mi?"] {
                let reply = try await c.send(question, spoken:true, voiceStatus:state)
                XCTAssertEqual(reply,state)
            }
        }
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertNil(Conversation.microphoneReply("Whisper nasıl çalışıyor?",spoken:true,status:nil))
    }
}
