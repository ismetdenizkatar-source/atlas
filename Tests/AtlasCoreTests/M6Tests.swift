import XCTest
@testable import AtlasCore

final class M6Tests: XCTestCase {
    func testEvidence() {
        XCTAssertFalse(M6.checked("[İşlem: muzik] Durdurdum.",request:"durdur",actions:[],links:[]).contains("Durdurdum"))
        XCTAssertFalse(M6.checked("8 derece.",request:"Hava nasıl?",actions:[],links:[]).contains("8"))
        XCTAssertEqual(M6.sources([["type":"web_search_tool_result","content":[["url":"https://example.com/weather"]]]]),["https://example.com/weather"])
        for bad in ["javascript:alert(1)","file:///etc","https://a@b.com","http://localhost","https://127.0.0.1"] {
            XCTAssertNil(M6.webURL(bad))
        }
    }
    func testMusic() {
        XCTAssertEqual(M6.mediaCommand("Atlas, durdur.",recent:true),"duraklat")
        XCTAssertNil(M6.mediaCommand("Durdur",recent:false))
        XCTAssertNil(M6.mediaCommand("Tuyo",recent:true))
        XCTAssertTrue(M6.tracksMatch("Judgment Day Stealth","Judgement Day — Stealth"))
        XCTAssertFalse(M6.tracksMatch("Tuyo","Hurt — Johnny Cash"))
        XCTAssertEqual(M6.playlist("Taç emojisi"),"👑")
        XCTAssertEqual(M6.playlist("Touch emoji"),"👑")
    }
    func testOptIn() {
        let key = UUID().uuidString
        let suite = UserDefaults(suiteName:key)!
        defer { suite.removePersistentDomain(forName:key) }
        let p = Preferences(suite)
        p.notes = "Kısa cevap"
        XCTAssertEqual(Preferences(suite).notes,p.notes)
        p.record("A")
        XCTAssertTrue(p.favorites.isEmpty)
        p.learnMusic = true
        p.record("B")
        XCTAssertEqual(p.favorites,["B"])
        p.learnMusic = false
        XCTAssertTrue(p.favorites.isEmpty)
    }
}

@MainActor
final class M6LoopTests: XCTestCase {
    func testFakeActionAndSources() async throws {
        let fake = FakeTransport([(200,endResponse("[İşlem: muzik → durdu] Durdurdum.")),
                                  (200,endResponse("Hava 12 derece."))])
        let c = Conversation(client:ClaudeClient(apiKey:"k",transport:fake),userName:nil,tools:FakeExecutor())
        let pause = try await c.send("Durdur")
        XCTAssertFalse(pause.contains("Durdurdum"))
        let weather = try await c.send("Hava nasıl?")
        XCTAssertFalse(weather.contains("12"))
    }

    func testImageUsedOnlyInTurn() async throws {
        let fake = FakeTransport([(200,toolUseResponse([("a","ekran")])), (200,endResponse("Gördüm."))])
        let executor = FakeExecutor()
        executor.outcome = .ok("özel-pencere")
        executor.outcome.jpeg = Data([1,2,3])
        let c = Conversation(client:ClaudeClient(apiKey:"k",transport:fake),userName:nil,tools:executor)
        _ = try await c.send("Ekrana bak")
        let body = try XCTUnwrap(fake.requests.last?.httpBody)
        XCTAssertTrue(String(decoding:body,as:UTF8.self).contains("AQID"))
        XCTAssertFalse(c.history.contains { $0.text.contains("özel-pencere") || $0.text.contains("AQID") })
    }
}

extension M6Tests {
    func testYouTubeActivePageAndFollowUp() {
        XCTAssertEqual(M6.videoCommand("Videoyu başlatabilirsin bu arada."), "oynat")
        XCTAssertEqual(M6.videoCommand("Atlas, videoyu duraklat."), "duraklat")
        XCTAssertNil(M6.videoCommand("Videoyu başlatma."))
        for query in ["Santis%20Rastafari", "Santis+Rastafari"] {
            XCTAssertEqual(M6.youtubePage("https://www.youtube.com/results?search_query=" + query + "&sp=abc"), .results("Santis Rastafari"))
        }
        XCTAssertEqual(M6.youtubePage("https://www.youtube.com/watch?t=2&v=abc-5678_01"), .video("abc-5678_01"))
        for invalid in ["https://www.youtube.com.evil.test/watch?v=abc-5678_01", "https://www.youtube.com/watch?v=short", "https://youtube.com:8080/results?search_query=abc", "https://youtube.com/watch?v=abc%22%205678_01"] {
            XCTAssertNil(M6.youtubePage(invalid))
        }
    }
}
