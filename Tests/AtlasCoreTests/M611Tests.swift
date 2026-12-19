import XCTest
@testable import AtlasCore

final class M611Tests: XCTestCase {
    func testRepeatedSentenceCollapsed() {
        XCTAssertEqual(TranscriptFilter.clean("Nasılsın? Nasılsın?"), "Nasılsın?")
        XCTAssertEqual(TranscriptFilter.clean("Bana müzik aç. Bana müzik aç."), "Bana müzik aç.")
        XCTAssertEqual(TranscriptFilter.clean("Atlas, saat kaç? Atlas, saat kaç?"), "Atlas, saat kaç?")
    }

    func testDifferentSentencesKept() {
        XCTAssertEqual(TranscriptFilter.clean("Nasılsın? İyi misin?"), "Nasılsın? İyi misin?")
        XCTAssertEqual(TranscriptFilter.clean("Evet evet, aç."), "Evet evet, aç.")
    }

    func testMusicRepliesAreConversational() {
        let replies = [
            MusicReply.nothingToPlay,
            MusicReply.catalogUncertain("Rauf Faik Mama", searchOpened: true),
            MusicReply.catalogUncertain("Rauf Faik Mama", searchOpened: false),
            MusicReply.openedNotConfirmed(artist: "Rauf Faik", title: "Mama"),
            MusicReply.searchShownNotConfirmed,
            MusicReply.notInCatalog,
            MusicReply.youtubeNeedsJavaScript,
            MusicReply.videoDidNotStart,
        ]
        for reply in replies {
            for jargon in ["doğrulayamadım", "katalog", "Apple Events üzerinden", "YouTube’a geçmedim", "arama alanını"] {
                XCTAssertFalse(reply.contains(jargon), "\(jargon) in: \(reply)")
            }
        }
        XCTAssertTrue(MusicReply.nothingToPlay.contains("Ne dinlemek istersin"))
        XCTAssertTrue(MusicReply.catalogUncertain("Rauf Faik Mama", searchOpened: true).contains("YouTube"))
        XCTAssertTrue(MusicReply.youtubeNeedsJavaScript.contains("Geliştirici"))
    }

    func testMusicToolTellsModelToAskFirst() {
        let music = ToolCatalog.definitions(timeZone: .current, includeExpert: false).first { $0["name"]?.stringValue == "muzik" }
        XCTAssertTrue((music?["description"]?.stringValue ?? "").contains("önce sor"))
    }
}
