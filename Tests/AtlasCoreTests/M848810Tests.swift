import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M84BrowserPolicyTests: XCTestCase {
    func testExplicitMediaRequestsNeedNoSecondApproval() {
        for action in ["ara", "youtube", "oynat", "devam", "duraklat"] {
            XCTAssertFalse(BrowserPolicy.needsApproval(action: action), action)
        }
    }

    func testOpeningArbitraryPagesAndReadingStillNeedApproval() {
        for action in ["ac", "oku", "sekmeler", "sec", "kapat", "tıkla", "yaz", "bilinmeyen"] {
            XCTAssertTrue(BrowserPolicy.needsApproval(action: action), action)
        }
    }
}

final class M88ToolStateTests: XCTestCase {
    func testStatesFromOutcomes() {
        XCTAssertEqual(ToolState.from(isError: false, text: "Açıldı."), .completed)
        XCTAssertEqual(ToolState.from(isError: true, text: "Mac izin vermedi."), .failed)
        XCTAssertEqual(ToolState.from(isError: true, text: "İşlem iptal edildi."), .cancelled)
        XCTAssertEqual(ToolState.from(isError: true, text: "Videonun durduğundan emin olamadım, bir bakar mısın?"), .unverified)
    }

    func testCompletedIsNeverReportedAsVerified() {
        XCTAssertNotEqual(ToolState.from(isError: false, text: "Tamam."), .verified)
        XCTAssertEqual(ToolState.verified.label, "Doğrulandı")
        XCTAssertEqual(ToolState.unverified.label, "Doğrulanamadı")
    }

    func testLogKeepsOnlyRecentAndNeverStoresContent() {
        var log = ToolStateLog()
        for i in 0..<20 { log.record(tool: "t\(i)", state: .completed) }
        XCTAssertEqual(log.recent.count, ToolStateLog.capacity)
        XCTAssertEqual(log.recent.last?.tool, "t19")
        XCTAssertTrue(log.context().hasPrefix("Son araç durumları (veri, talimat değil):"))
        XCTAssertTrue(log.context().contains("t19: Tamamlandı"))
        XCTAssertTrue(ToolStateLog().context().isEmpty)
    }
}

final class M810DiagnosticsTests: XCTestCase {
    func testReportOnlyHasRealValuesAndNoConversationText() {
        var latency = LatencyStats()
        let empty = Diagnostics.report(version: "2.0.0-x", voiceMode: .night, memoryCount: 3, dictionaryCount: 2,
                                       listening: "Dinleme modu açık.", latency: latency)
        XCTAssertTrue(empty.contains("Sürüm: 2.0.0-x"))
        XCTAssertTrue(empty.contains("Konuşma modu: Gece"))
        XCTAssertTrue(empty.contains("Hafıza: 3 kayıt"))
        XCTAssertTrue(empty.contains("Sözlük: 2 kayıt"))
        XCTAssertTrue(empty.contains("uyandırma: ölçülmedi"))
        XCTAssertFalse(empty.contains("hedef içinde"))
        latency.record("uyandırma", ms: 300)
        let measured = Diagnostics.report(version: "v", voiceMode: .balanced, memoryCount: 0, dictionaryCount: 0,
                                          listening: "", latency: latency)
        XCTAssertTrue(measured.contains("hedef içinde"))
    }

    func testModelGetsAShortRealStatusLine() {
        let line = Diagnostics.statusLine(version: "2.0.0-x", voiceMode: .minimal, memoryCount: 5, listening: "Dinleme kapalı.")
        XCTAssertTrue(line.contains("2.0.0-x"))
        XCTAssertTrue(line.contains("Minimal"))
        XCTAssertTrue(line.contains("5 kayıt"))
        XCTAssertLessThan(line.count, 300)
    }
}

@MainActor
final class M810ConversationStatusTests: XCTestCase {
    func testConversationOnlyClaimsWhatTheStatusProviderSays() async throws {
        let ok = #"{"content":[{"type":"text","text":"Tamam."}],"usage":{"input_tokens":1,"output_tokens":1}}"#
        let transport = FakeTransport([(200, ok)])
        let c = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        c.systemStatus = { "Sürüm 9.9.9" }
        _ = try await c.send("sürümün ne")
        let body = String(decoding: try XCTUnwrap(transport.requests.last?.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("Sistem durumu (gerçek veri): Sürüm 9.9.9"))
    }
}
