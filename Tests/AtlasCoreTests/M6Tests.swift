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
