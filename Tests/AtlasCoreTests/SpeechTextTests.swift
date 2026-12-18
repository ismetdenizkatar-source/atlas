import XCTest
@testable import AtlasCore

final class SpeechTextTests: XCTestCase {
    func testMarkdownStripped() {
        XCTAssertEqual(SpeechText.forSpeech("**Merhaba** _dünya_ `kod`"), "Merhaba dünya kod")
    }

    func testLinksSpoken() {
        XCTAssertEqual(SpeechText.forSpeech("Bak: [Anthropic](https://x.y) ve https://a.b/c"), "Bak: Anthropic ve bağlantı")
    }

    func testListBecomesSentences() {
        let spoken = SpeechText.forSpeech("- bir\n- iki\n1. üç")
        XCTAssertFalse(spoken.contains("-"))
        XCTAssertFalse(spoken.contains("1."))
        let bir = try! XCTUnwrap(spoken.range(of: "bir"))
        let iki = try! XCTUnwrap(spoken.range(of: "iki"))
        XCTAssertLessThan(bir.lowerBound, iki.lowerBound)
    }

    func testEmojiRemoved() {
        XCTAssertEqual(SpeechText.forSpeech("Harika 🎉"), "Harika")
        XCTAssertEqual(SpeechText.forSpeech("Saat 10:30 👍 oldu"), "Saat 10:30 oldu")
    }

    func testChunksSplitSentences() {
        let text = "Bu ilk cümle oldukça uzun bir cümle. Bu da ikinci uzun cümlemiz burada! Üçüncüsü soru mu acaba?"
        XCTAssertEqual(SpeechText.chunks(text), [
            "Bu ilk cümle oldukça uzun bir cümle.",
            "Bu da ikinci uzun cümlemiz burada!",
            "Üçüncüsü soru mu acaba?",
        ])
    }

    func testShortPiecesMerged() {
        XCTAssertEqual(SpeechText.chunks("Evet. Tamam. Bu cümle yeterince uzun bir cümle."),
                       ["Evet. Tamam. Bu cümle yeterince uzun bir cümle."])
    }

    func testLongSentenceSplitAtComma() {
        let long = String(repeating: "kelime ", count: 20) + "virgül, " + String(repeating: "devam ", count: 20) + "bitti."
        let chunks = SpeechText.chunks(long, maxLength: 220)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 220 })
        XCTAssertEqual(chunks.joined(separator: " ").split(separator: " ").count, long.split(separator: " ").count)
    }
}

final class WakeWordTests: XCTestCase {
    func testWakeCommand() {
        XCTAssertEqual(WakeWord.parse("Atlas, saat kaç?"), .command("saat kaç?"))
    }

    func testWakeHey() {
        XCTAssertEqual(WakeWord.parse("hey ATLAS müziği aç"), .command("müziği aç"))
    }

    func testWakeOnly() {
        XCTAssertEqual(WakeWord.parse("Atlas."), .wakeOnly)
        XCTAssertEqual(WakeWord.parse("  atlas  "), .wakeOnly)
    }

    func testMidSentenceIsNotWake() {
        XCTAssertEqual(WakeWord.parse("dün atlas okyanusunu izledim"), .none)
    }

    func testAtlasPrefixWordIsNotWake() {
        XCTAssertEqual(WakeWord.parse("atlasın haritası"), .none)
    }

    func testEndPhrases() {
        for phrase in ["Tamam, teşekkürler.", "teşekkürler", "Sağ ol!", "bu kadar", "Görüşürüz", "dinlemeyi kapat"] {
            XCTAssertTrue(WakeWord.isEnd(phrase), phrase)
        }
    }

    func testEndPhraseInsideCommandIsNotEnd() {
        XCTAssertFalse(WakeWord.isEnd("teşekkürler, şimdi şu dosyayı bul"))
        XCTAssertFalse(WakeWord.isEnd("kapat şu müziği"))
    }
}
