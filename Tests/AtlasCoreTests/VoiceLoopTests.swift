import XCTest
@testable import AtlasCore

@MainActor
final class FakeListener: Listener {
    var script: [String?]
    var timeouts: [TimeInterval] = []
    var stopped = false
    init(_ script: [String?]) { self.script = script }
    func listen(timeout: TimeInterval) async -> String? {
        timeouts.append(timeout)
        if stopped || script.isEmpty { return nil }
        return script.removeFirst()
    }
    func stop() { stopped = true }
}

@MainActor
final class FakeSpeaker: Speaker {
    var spoken: [String] = []
    var stopped = false
    var onSpeak: (() -> Void)?
    func speak(_ text: String) async { spoken.append(text); onSpeak?() }
    func stop() { stopped = true }
}

@MainActor
final class VoiceLoopTests: XCTestCase {
    private var events: [VoiceEvent] = []
    private var asked: [String] = []

    private func makeLoop(_ listener: FakeListener, _ speaker: FakeSpeaker,
                          reply: @escaping (String) throws -> String = { "Cevap: \($0)" },
                          now: @escaping () -> Date = Date.init) -> VoiceLoop {
        events = []; asked = []
        return VoiceLoop(listener: listener, speaker: speaker, respond: { [unowned self] text in
            self.asked.append(text)
            return try reply(text)
        }, onEvent: { [unowned self] in self.events.append($0) }, now: now)
    }

    func testFirstCommandSkipsListening() async {
        let listener = FakeListener([nil])
        let loop = makeLoop(listener, FakeSpeaker())
        await loop.runConversation(firstCommand: "yarın ne var")
        XCTAssertEqual(asked, ["yarın ne var"])
        XCTAssertEqual(listener.timeouts, [8]) // only the follow-up listen
    }

    func testFollowUpContinues() async {
        let speaker = FakeSpeaker()
        let loop = makeLoop(FakeListener(["merhaba", "nasılsın", nil]), speaker)
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(asked, ["merhaba", "nasılsın"])
        XCTAssertEqual(speaker.spoken, ["Cevap: merhaba", "Cevap: nasılsın"])
        XCTAssertEqual(events.last, .ended)
    }

    func testSilenceEnds() async {
        let loop = makeLoop(FakeListener([nil]), FakeSpeaker())
        await loop.runConversation(firstCommand: nil)
        XCTAssertTrue(asked.isEmpty)
        XCTAssertEqual(events, [.listening, .ended])
    }

    func testEndPhraseSaysGoodbye() async {
        let speaker = FakeSpeaker()
        let loop = makeLoop(FakeListener(["merhaba", "tamam teşekkürler"]), speaker)
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(asked, ["merhaba"])
        XCTAssertEqual(speaker.spoken.last, "Tamam, ihtiyacın olursa buradayım.")
        XCTAssertEqual(events.last, .ended)
    }

    func testErrorIsSpokenAndEnds() async {
        let speaker = FakeSpeaker()
        let loop = makeLoop(FakeListener(["merhaba", "devam"]), speaker, reply: { _ in throw AtlasError.noCredit })
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(speaker.spoken, [AtlasError.noCredit.turkishMessage])
        XCTAssertTrue(events.contains(.info(AtlasError.noCredit.turkishMessage)))
        XCTAssertEqual(asked, ["merhaba"])
        XCTAssertEqual(events.last, .ended)
    }

    func testSpokenTextIsCleaned() async {
        let speaker = FakeSpeaker()
        let loop = makeLoop(FakeListener([nil]), speaker, reply: { _ in "**Selam** 🎉" })
        await loop.runConversation(firstCommand: "merhaba")
        XCTAssertEqual(speaker.spoken, ["Selam"])
        XCTAssertTrue(events.contains(.replied("**Selam** 🎉")))
    }

    func testListeningModeIgnoresNonWake() async {
        let start = Date()
        var calls = 0
        let loop = makeLoop(FakeListener(["bugün hava güzel", "Atlas yarın ne var"]), FakeSpeaker(), now: {
            calls += 1
            return start.addingTimeInterval(Double(calls) * 100)
        })
        await loop.runListeningMode(until: start.addingTimeInterval(600))
        XCTAssertEqual(asked, ["yarın ne var"])
        XCTAssertEqual(Array(events.prefix(3)), [.waitingForWake, .waitingForWake, .heard("yarın ne var")])
        if let end = events.firstIndex(of: .ended) {
            XCTAssertEqual(events.dropFirst(end + 1).first, .waitingForWake)
        } else { XCTFail("A completed conversation must return to wake mode") }
    }

    func testWakeOnlyAsksEfendim() async {
        let speaker = FakeSpeaker()
        let start = Date()
        var calls = 0
        let loop = makeLoop(FakeListener(["Atlas", "nasılsın", nil]), speaker, now: {
            calls += 1
            return calls > 1 ? start.addingTimeInterval(1000) : start
        })
        await loop.runListeningMode(until: start.addingTimeInterval(600))
        XCTAssertEqual(speaker.spoken.first, "Efendim?")
        XCTAssertEqual(asked, ["nasılsın"])
        XCTAssertTrue(events.contains(.awakened))
    }

    func testListeningModeStopsAtDeadline() async {
        let start = Date()
        let loop = makeLoop(FakeListener(["a", "b", "c"]), FakeSpeaker(), now: { start.addingTimeInterval(601) })
        await loop.runListeningMode(until: start.addingTimeInterval(600))
        XCTAssertTrue(events.contains { if case .info(let m) = $0 { return m.contains("10 dakika") } else { return false } })
        XCTAssertTrue(asked.isEmpty)
    }

    func testCancelStops() async {
        let listener = FakeListener(["merhaba", "devam", "daha"])
        let speaker = FakeSpeaker()
        var loop: VoiceLoop!
        loop = makeLoop(listener, speaker, reply: { _ in
            loop.cancel()
            return "tamam"
        })
        await loop.runConversation(firstCommand: nil)
        XCTAssertTrue(listener.stopped)
        XCTAssertTrue(speaker.stopped)
        XCTAssertEqual(asked, ["merhaba"])
        XCTAssertFalse(loop.isRunning)
    }
}

extension VoiceLoopTests {
    func testSecondWakeStaysLocal() async {
        let speaker = FakeSpeaker()
        let loop = makeLoop(FakeListener(["atlas", "nasılsın", nil]), speaker)
        await loop.runConversation(firstCommand:nil)
        XCTAssertEqual(asked, ["nasılsın"])
        XCTAssertEqual(speaker.spoken.first, "Efendim?")
    }
}

extension VoiceLoopTests {
    func testLongReplyStaysInChatAndCanBeReadInFull() async {
        let speaker = FakeSpeaker()
        let answer = "İstanbul'da hava açık. Yağış beklenmiyor. Rüzgâr hafif."
        let loop = makeLoop(FakeListener(["Detaylı anlat", nil]), speaker, reply: { _ in answer })
        await loop.runConversation(firstCommand: "Hava nasıl?")
        XCTAssertTrue(events.contains(.replied(answer)))
        XCTAssertEqual(speaker.spoken, [answer, answer])
        let sentence = String(repeating: "kelime ", count: 100) + "bitti."
        XCTAssertEqual(SpeechText.spokenReply(sentence + " Sonraki cümle.", request: "nasıl"), sentence + " " + SpeechText.moreOnScreen)
        XCTAssertEqual(SpeechText.spokenReply(sentence, request: "Uzunca bir cümle kur."), sentence)
    }

    func testCancelledResponseYieldsToNewCommand() async {
        let speaker = FakeSpeaker()
        let loop = makeLoop(FakeListener(["Müziği durdur", nil]), speaker, reply: {
            if $0 == "Hava nasıl?" { throw CancellationError() }
            return "Duraklatıldı."
        })
        await loop.runConversation(firstCommand: "Hava nasıl?")
        XCTAssertEqual(asked, ["Hava nasıl?", "Müziği durdur"])
        XCTAssertEqual(speaker.spoken, ["Duraklatıldı."])
    }
}

extension VoiceLoopTests {
    func testWakeAgainAfterFollowUpTimesOut() async {
        let speaker = FakeSpeaker()
        let listener = FakeListener(["Atlas.", nil, "Atlas!", "yarın ne var", nil])
        let start = Date()
        var checks = 0
        let loop = makeLoop(listener, speaker, now: {
            checks += 1
            return start.addingTimeInterval(Double(checks))
        })
        await loop.runListeningMode(until: start.addingTimeInterval(5))
        XCTAssertEqual(speaker.spoken, ["Efendim?", "Efendim?", "Cevap: yarın ne var"])
        XCTAssertEqual(events.filter { $0 == .awakened }.count, 2)
        XCTAssertEqual(asked, ["yarın ne var"])
        XCTAssertEqual(listener.timeouts, [55, 8, 55, 8, 8])
    }
}

extension VoiceLoopTests {
    func testMicrophoneOffReallyEndsWakeLoopWithoutModelCall() async {
        let mic = FakeListener(["Atlas, mikrofon kapat.", "Atlas yarın ne var?"])
        let speaker = FakeSpeaker()
        let loop = makeLoop(mic, speaker)
        await loop.runListeningMode(until: nil)
        XCTAssertTrue(asked.isEmpty)
        XCTAssertTrue(mic.stopped)
        XCTAssertTrue(speaker.stopped)
        XCTAssertTrue(speaker.spoken.isEmpty)
        XCTAssertTrue(events.contains(.replied(VoiceLoop.microphoneOff)))
        XCTAssertEqual(mic.timeouts, [55])
        XCTAssertFalse(loop.isRunning)
    }

    func testStopInFollowUpDoesNotResumeWakeListening() async {
        let mic = FakeListener(["Atlas", "Atlas, mikrofonu kapatır mısın?", "Atlas"])
        let loop = makeLoop(mic, FakeSpeaker())
        await loop.runListeningMode(until: nil)
        XCTAssertTrue(mic.stopped)
        XCTAssertTrue(asked.isEmpty)
        XCTAssertEqual(mic.timeouts, [55, 8])
    }

    func testStopIsAnExplicitRequest() async {
        for text in ["dinlemeyi kapat", "Atlas, dinleme modunu kapat", "Mikrofonu durdur."] {
            XCTAssertTrue(WakeWord.microphoneOff(text))
        }
        for text in ["mikrofonu kapatma", "mikrofonu kapat dedim mi", "müziği kapat", "mikrofon açık mı", "sadece kapat"] {
            XCTAssertFalse(WakeWord.microphoneOff(text))
        }
    }
}

extension VoiceLoopTests {
    func testSongPlaybackRequiresNewWakeAndIgnoresLyrics() async {
        let first = Date()
        var now = 0
        let mic = FakeListener(["Atlas, Adele Lovesong çal", "İngilizce karışık.", "Come on.", "Şarkı.", "Atlas, durdur", nil])
        var playing = false
        let speaker = FakeSpeaker()
        let loop = makeLoop(mic, speaker, reply: { text in
            playing = text != "durdur"
            return playing ? "Çalıyor: Lovesong — Adele" : "Duraklatıldı."
        }, now: {
            now += 1
            return first.addingTimeInterval(Double(now))
        })
        loop.mediaPlaying = { playing }
        await loop.runListeningMode(until: first.addingTimeInterval(11))
        XCTAssertEqual(asked, ["Adele Lovesong çal","durdur"])
        XCTAssertEqual(speaker.spoken, ["Çalıyor: Lovesong — Adele","Duraklatıldı."])
        XCTAssertEqual(mic.timeouts, [55,55,55,55,55,8])
    }

    func testWakeOpensOneCommandDuringMusic() async {
        let start = Date()
        var n = 0
        let loop = makeLoop(FakeListener(["Atlas", "yarın ne var", "müzik sözü"]), FakeSpeaker(), now: {
            n += 1
            return start.addingTimeInterval(Double(n))
        })
        loop.mediaPlaying = { true }
        await loop.runListeningMode(until: start.addingTimeInterval(5))
        XCTAssertEqual(asked, ["yarın ne var"])
    }
}
