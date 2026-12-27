import XCTest
@testable import AtlasCore

final class M81LocalCommandTests: XCTestCase {
    func testParsesTheSimpleCommandsWithoutAnyModel() {
        let cases: [(String, LocalCommand)] = [
            ("Sus", .stopSpeaking), ("Atlas, sus", .stopSpeaking), ("tamam sus", .stopSpeaking), ("Sessiz ol.", .stopSpeaking),
            ("Saat kaç?", .time), ("Atlas saat kaç", .time), ("şimdi saat kaç", .time),
            ("Sesi aç", .volumeUp), ("Sesi biraz kıs", .volumeDown), ("Atlas, sesi kıs.", .volumeDown), ("Sessize al", .mute),
            ("Sonraki şarkı", .nextTrack), ("Önceki şarkı", .previousTrack), ("Atlas sıradaki şarkıya geç", .nextTrack),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(LocalCommand.parse(text), expected, text)
        }
    }

    func testOrdinarySentencesAreNotLocalCommands() {
        for text in ["Sus pus olmuş ortalık, bunu açıkla", "saat kaçta kalkmalıyım yarın", "sesi açık bırakır mısın mağazada",
                     "Sonraki şarkı hangi albümde", "müzik aç", "hava nasıl"] {
            XCTAssertNil(LocalCommand.parse(text), text)
        }
    }

    func testTimeReplyIsSpokenInTurkishTime() {
        let zone = TimeZone(identifier: "Europe/Istanbul")!
        let date = ISO8601DateFormatter().date(from: "2026-12-21T16:31:00Z")! // 19:31 in Istanbul
        XCTAssertEqual(LocalCommand.timeReply(now: date, timeZone: zone), "Saat 19.31.")
    }
}

@MainActor
final class M81VoiceLoopTests: XCTestCase {
    private var events: [VoiceEvent] = []
    private var asked: [String] = []

    private func makeLoop(_ listener: FakeListener, _ speaker: FakeSpeaker, now: @escaping () -> Date = Date.init) -> VoiceLoop {
        events = []; asked = []
        let loop = VoiceLoop(listener: listener, speaker: speaker, respond: { [unowned self] text in
            self.asked.append(text)
            return "Cevap: \(text)"
        }, onEvent: { [unowned self] in self.events.append($0) })
        loop.clock = now
        return loop
    }

    func testTimeIsAnsweredLocallyWithoutCallingTheModel() async {
        let speaker = FakeSpeaker()
        let fixed = ISO8601DateFormatter().date(from: "2026-12-21T16:31:00Z")!
        let loop = makeLoop(FakeListener(["saat kaç", nil]), speaker, now: { fixed })
        loop.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        await loop.runConversation(firstCommand: nil)
        XCTAssertTrue(asked.isEmpty)
        XCTAssertEqual(speaker.spoken, ["Saat 19.31."])
    }

    func testLocalCommandIsHandedToTheAppAndSpokenBack() async {
        let speaker = FakeSpeaker()
        let loop = makeLoop(FakeListener(["sonraki şarkı", nil]), speaker)
        var received: [LocalCommand] = []
        loop.runLocal = { command in received.append(command); return "Sonraki şarkıya geçtim." }
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(received, [.nextTrack])
        XCTAssertTrue(asked.isEmpty)
        XCTAssertEqual(speaker.spoken, ["Sonraki şarkıya geçtim."])
    }

    func testLocalCommandTheAppCannotHandleFallsBackToTheModel() async {
        let speaker = FakeSpeaker()
        let loop = makeLoop(FakeListener(["sonraki şarkı", nil]), speaker)
        loop.runLocal = { _ in nil }
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(asked, ["sonraki şarkı"])
    }

    func testSusStopsSpeechAndSaysNothing() async {
        let speaker = FakeSpeaker()
        let loop = makeLoop(FakeListener(["sus", nil]), speaker)
        await loop.runConversation(firstCommand: nil)
        XCTAssertTrue(speaker.stopped)
        XCTAssertTrue(speaker.spoken.isEmpty)
        XCTAssertTrue(asked.isEmpty)
    }

    func testTheSameUtteranceTwiceInQuickSuccessionRunsOnce() async {
        let speaker = FakeSpeaker()
        let fixed = Date(timeIntervalSince1970: 1_000)
        let loop = makeLoop(FakeListener(["hava nasıl", "hava nasıl", nil]), speaker, now: { fixed })
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(asked, ["hava nasıl"])
    }

    func testTheSameUtteranceMuchLaterRunsAgain() async {
        var clock = Date(timeIntervalSince1970: 1_000)
        let speaker = FakeSpeaker()
        let listener = FakeListener(["hava nasıl", "hava nasıl", nil])
        let loop = makeLoop(listener, speaker, now: { clock })
        loop.respondStreaming = nil
        let task = Task { await loop.runConversation(firstCommand: nil) }
        // Move the clock forward as the loop runs: each speak() advances time by 10 s.
        speaker.onSpeak = { clock = clock.addingTimeInterval(10) }
        await task.value
        XCTAssertEqual(asked, ["hava nasıl", "hava nasıl"])
    }

    func testTwentyAtlasCallsDoNotPileUpEfendimOrTasks() async {
        let speaker = FakeSpeaker()
        let fixed = Date(timeIntervalSince1970: 1_000)
        let loop = makeLoop(FakeListener(Array(repeating: "Atlas", count: 20) + [nil, nil, nil, nil]), speaker, now: { fixed })
        await loop.runListeningMode(until: nil)
        XCTAssertLessThanOrEqual(speaker.spoken.filter { $0 == VoiceLoop.efendim }.count, 1)
        XCTAssertTrue(asked.isEmpty)
        XCTAssertEqual(loop.pendingSpeechCount, 0)
    }

    func testFirstSpeechAndLocalCommandLatencyAreMeasured() async {
        var clock = Date(timeIntervalSince1970: 1_000)
        let speaker = FakeSpeaker()
        speaker.onSpeak = { clock = clock.addingTimeInterval(0.2) }
        let loop = makeLoop(FakeListener(["saat kaç", "merhaba", nil]), speaker, now: { clock })
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(loop.latency.summary("yerel komut")?.count, 1)
        XCTAssertEqual(loop.latency.summary("ilk sesli yanıt")?.count, 2)
    }
}

final class M81LatencyTests: XCTestCase {
    func testMeanAndP95UseNearestRank() {
        var stats = LatencyStats()
        for value in 1...20 { stats.record("x", ms: Double(value) * 10) }
        let summary = stats.summary("x")!
        XCTAssertEqual(summary.count, 20)
        XCTAssertEqual(summary.mean, 105, accuracy: 0.001)
        XCTAssertEqual(summary.p95, 190, accuracy: 0.001)
    }

    func testMemoryStaysBoundedOnLongRuns() {
        var stats = LatencyStats()
        for value in 0..<5_000 { stats.record("x", ms: Double(value)) }
        XCTAssertEqual(stats.summary("x")?.count, LatencyStats.capacity)
        XCTAssertEqual(stats.summary("x")?.p95 ?? 0, 4_990, accuracy: 15) // only the newest samples remain
    }

    func testReportNeverClaimsAnUnmeasuredTarget() {
        var stats = LatencyStats()
        stats.record("yerel komut", ms: 40)
        stats.record("ilk sesli yanıt", ms: 2_600)
        let report = stats.report()
        XCTAssertTrue(report.contains("yerel komut"))
        XCTAssertTrue(report.contains("hedef içinde"))
        XCTAssertTrue(report.contains("hedef dışında"))
        XCTAssertTrue(report.contains("uyandırma: ölçülmedi"))
        XCTAssertTrue(report.contains("kesme (susma): ölçülmedi"))
    }
}
