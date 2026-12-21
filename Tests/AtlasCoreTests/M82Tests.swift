import XCTest
@testable import AtlasCore

final class M82PolicyTests: XCTestCase {
    func testIncompleteSentencesWaitForTheRest() {
        for text in ["Atlas bana Apple Music üzerinden", "bana şu şarkıyı", "müzik aç ve", "Rastafari şarkısını açar mısın,", "şey…", "Atlas bana"] {
            XCTAssertTrue(EndpointPolicy.looksIncomplete(text), text)
        }
    }

    func testCompleteSentencesDoNotWait() {
        for text in ["SanTiZ'in Rastafari şarkısını aç", "saat kaç", "hava nasıl", "ben de", "Atlas", "müziği durdur."] {
            XCTAssertFalse(EndpointPolicy.looksIncomplete(text), text)
        }
    }

    func testHoldAndGoodbyePhrases() {
        for text in ["bir saniye", "Bir saniye dur", "bir dakika", "Atlas, bekle bir saniye"] { XCTAssertTrue(WakeWord.isHold(text), text) }
        XCTAssertFalse(WakeWord.isHold("bir saniye kaç dakikadır"))
        for text in ["görüşürüz", "hoşça kal", "sonra görüşürüz", "iyi geceler"] { XCTAssertTrue(WakeWord.isEnd(text), text) }
    }

    func testForeignNoiseWithoutWakeIsDroppedButSongNamesStay() {
        XCTAssertNil(TranscriptFilter.clean("you know the way that it is"))
        XCTAssertNotNil(TranscriptFilter.clean("Creep"))
        XCTAssertNotNil(TranscriptFilter.clean("Atlas, play the song that you like"))
        XCTAssertNotNil(TranscriptFilter.clean("Şu şarkı the best of you mu"))
    }

    func testConversationSecondsDefaultAndLimits() {
        let defaults = UserDefaults(suiteName: "m82-\(UUID().uuidString)")!
        let settings = Settings(defaults: defaults, secrets: MemorySecretStore())
        XCTAssertEqual(settings.conversationSeconds, 8)
        settings.conversationSeconds = 1
        XCTAssertEqual(settings.conversationSeconds, 4)
        settings.conversationSeconds = 600
        XCTAssertEqual(settings.conversationSeconds, 60)
        settings.conversationSeconds = 20
        XCTAssertEqual(settings.conversationSeconds, 20)
    }
}

@MainActor
final class M82VoiceLoopTests: XCTestCase {
    private var asked: [String] = []

    private func makeLoop(_ listener: FakeListener, _ speaker: FakeSpeaker) -> VoiceLoop {
        asked = []
        return VoiceLoop(listener: listener, speaker: speaker, respond: { [unowned self] text in
            self.asked.append(text)
            return "Cevap"
        }, onEvent: { _ in })
    }

    func testPauseInTheMiddleOfACommandIsOneCommand() async {
        let listener = FakeListener(["Atlas bana Apple Music üzerinden", "SanTiZ'in Rastafari şarkısını aç", nil])
        let loop = makeLoop(listener, FakeSpeaker())
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(asked, ["Atlas bana Apple Music üzerinden SanTiZ'in Rastafari şarkısını aç"])
        XCTAssertEqual(listener.timeouts.dropFirst().first, VoiceLoop.continuationTimeout)
    }

    func testIncompleteFirstCommandAlsoWaits() async {
        let listener = FakeListener(["SanTiZ'in Rastafari şarkısını aç", nil])
        let loop = makeLoop(listener, FakeSpeaker())
        await loop.runConversation(firstCommand: "bana şu şarkıyı")
        XCTAssertEqual(asked, ["bana şu şarkıyı SanTiZ'in Rastafari şarkısını aç"])
    }

    func testIncompleteCommandWithNoContinuationIsStillSent() async {
        let loop = makeLoop(FakeListener(["müzik aç ve", nil, nil]), FakeSpeaker())
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(asked, ["müzik aç ve"])
    }

    func testBirSaniyeWaitsWithoutAnsweringAndKeepsTheSession() async {
        let speaker = FakeSpeaker()
        let listener = FakeListener(["bir saniye", "hava nasıl", nil])
        let loop = makeLoop(listener, speaker)
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(asked, ["hava nasıl"])
        XCTAssertEqual(listener.timeouts.dropFirst().first, VoiceLoop.holdTimeout)
        XCTAssertFalse(speaker.spoken.contains("Cevap: bir saniye"))
    }

    func testConversationTimeoutIsConfigurable() async {
        let listener = FakeListener([nil])
        let loop = makeLoop(listener, FakeSpeaker())
        loop.conversationTimeout = 20
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(listener.timeouts, [20])
    }
}
