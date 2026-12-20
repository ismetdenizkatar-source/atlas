import XCTest
@testable import AtlasCore

final class M77LongReplyTests: XCTestCase {
    func testNewsLengthAnswerIsSpokenInFull() {
        let reply = "Almanya'da aşırı sağcı bir eyalet başbakanı göreve başladı. İlk konuşmasında yeni bir ofis kuracağını açıkladı. Planında sığınmacılar için çalışma zorunluluğu var. Eleştirmenler planı sert buluyor."
        XCTAssertEqual(SpeechText.spokenReply(reply, request: "Almanya haberini anlatır mısın"), reply)
    }

    func testKeepTalkingCountsAsDetail() {
        XCTAssertTrue(SpeechText.wantsDetail("Konuşmaya devam edebilirsin"))
        XCTAssertTrue(SpeechText.wantsDetail("devam et"))
    }

    func testCutReplyEndsAtTheLastFullSentence() {
        XCTAssertEqual(SpeechText.completeSentences("Birinci cümle. İkinci yar"), "Birinci cümle.")
        XCTAssertEqual(SpeechText.completeSentences("Hiç nokta yok"), "Hiç nokta yok…")
    }
}

@MainActor
final class M77TokenLimitTests: XCTestCase {
    func testReplyCutByTheTokenLimitDoesNotEndMidWord() async throws {
        let cut = #"{"content":[{"type":"text","text":"Ofis kurulacak. Sözü veri"}],"stop_reason":"max_tokens"}"#
        let transport = FakeTransport([(200, cut)])
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil, tools: FakeExecutor())
        let reply = try await conversation.send("detaylı anlat", spoken: true)
        XCTAssertEqual(reply, "Ofis kurulacak.")
        XCTAssertGreaterThanOrEqual(Conversation.spokenMaxTokens, 2500)
    }
}
