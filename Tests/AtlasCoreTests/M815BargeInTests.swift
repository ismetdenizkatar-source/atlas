import XCTest
@testable import AtlasCore

final class M815BargeInTests: XCTestCase {
    /// 20 ms of tone with the given loudness.
    private func frame(_ rms: Double) -> [Float] { (0..<320).map { Float(rms * 1.41421356 * sin(Double($0) * 0.3)) } }

    /// ATLAS talks (level changes like syllables), its echo reaches the microphone, the user may talk on top.
    private func run(_ d: inout BargeInDetector, seconds: Double, echo: Double = 0.3, from start: Int = 0, volume: inout Double,
                     user: (Double) -> Double = { _ in 0 }) -> [(BargeInDetector.Action, Double)] {
        var out: [(BargeInDetector.Action, Double)] = []
        for i in 0..<Int(seconds / 0.02) {
            let t = Double(i) * 0.02
            let own = 0.05 + 0.03 * sin(Double(i + start) * 0.35)
            let e = own * echo * volume, u = user(t)
            let action = d.push(frame((e * e + u * u + 0.0008 * 0.0008).squareRoot()), playing: 0.08)
            if action == .duck { volume = Double(BargeInDetector.duckedVolume) }
            if action == .restore { volume = 1 }
            if action != .none { out.append((action, t)) }
        }
        return out
    }

    func testOwnEchoAloneIsNeverTakenForTheUser() {
        for echo in [0.05, 0.3, 1.0] {
            var d = BargeInDetector(), volume = 1.0
            XCTAssertFalse(run(&d, seconds: 60, echo: echo, volume: &volume).contains { $0.0 == .verify })
        }
    }

    func testTheUserIsNoticedAtOnceAndVerifiedAfterTheWord() {
        var d = BargeInDetector(), volume = 1.0
        _ = run(&d, seconds: 3, volume: &volume)
        let actions = run(&d, seconds: 3, volume: &volume, user: { $0 > 0.5 && $0 < 1.3 ? 0.05 : 0 })
        XCTAssertEqual(actions.map(\.0), [.duck, .verify])
        XCTAssertLessThan(actions[0].1, 0.7)
        XCTAssertLessThan(actions[1].1, 1.9)
        XCTAssertTrue(d.isDucked)
        d.rejected()
        XCTAssertFalse(d.isDucked)
    }

    func testPausesWhileTheUserIsStillTalking() {
        var d = BargeInDetector(), now = 0.0, paused: Double?, verified: Double?
        /// Echo and user, with ATLAS really silent after the pause.
        func step(user: Double) {
            let own = paused == nil ? 0.05 + 0.03 * sin(now * 17) : 0
            let volume = d.isDucked ? Double(BargeInDetector.duckedVolume) : 1
            let e = own * 0.3 * volume
            switch d.push(frame((e * e + user * user + 0.0008 * 0.0008).squareRoot()), playing: paused == nil ? 0.08 : 0, pausing: true) {
            case .pause: paused = now
            case .verify: verified = now
            default: break
            }
            now += 0.02
        }
        while now < 3 { step(user: 0) }
        XCTAssertNil(paused)
        while now < 4 { step(user: 0.05) } // one second of talking
        XCTAssertLessThan(paused ?? 9, 3.5, "silent within half a second, before the user has finished")
        XCTAssertNil(verified)
        while now < 5 { step(user: 0) }
        XCTAssertLessThan(verified ?? 9, 4.6)
    }

    func testOnceSilentAnyRealWordsCount() {
        let reply = "Bugün hava güneşli, yarın yağmur bekleniyor."
        XCTAssertEqual(BargeInText.decidePaused("Dur.", playback: reply), .stop)
        XCTAssertEqual(BargeInText.decidePaused("[ses belirsiz]", playback: reply), .stop, "a short word Whisper is not sure about")
        XCTAssertEqual(BargeInText.decidePaused("Bir dakika, onu sormadım", playback: reply), .command("Bir dakika, onu sormadım"))
        XCTAssertEqual(BargeInText.decidePaused("Peki İzmir nasıl", playback: reply), .command("Peki İzmir nasıl"))
        for text in [nil, "", "Hı hı.", "Evet.", "yarın yağmur bekleniyor", "İzlediğiniz için teşekkürler."] {
            XCTAssertEqual(BargeInText.decidePaused(text, playback: reply), .ignore, text ?? "nil")
        }
    }

    func testAJumpInEchoIsTestedAndSpeechGoesOn() {
        var d = BargeInDetector(), volume = 1.0
        _ = run(&d, seconds: 3, echo: 0.1, volume: &volume)
        let actions = run(&d, seconds: 10, echo: 0.3, volume: &volume).map(\.0)
        XCTAssertFalse(actions.contains(.verify))
        XCTAssertEqual(volume, 1)
    }

    func testMacVoiceGoesStraightToTheTranscript() {
        var d = BargeInDetector()
        for _ in 0..<100 { _ = d.push(frame(0.01), playing: nil) }
        var seen: [BargeInDetector.Action] = []
        for i in 0..<100 { let a = d.push(frame(i < 40 ? 0.08 : 0.01), playing: nil); if a != .none { seen.append(a) } }
        XCTAssertEqual(seen, [.verify])
    }

    func testWhatCountsAsAnInterruption() {
        let reply = "Bugün hava güneşli, yarın yağmur bekleniyor."
        XCTAssertEqual(BargeInText.decide("Hey Atlas!", playback: reply), .stop)
        XCTAssertEqual(BargeInText.decide("Etlas.", playback: reply), .stop)
        XCTAssertEqual(BargeInText.decide("yarın yağmur Atlas", playback: reply), .stop) // own words in front
        XCTAssertEqual(BargeInText.decide("Atlas, dur.", playback: reply), .stop)
        XCTAssertEqual(BargeInText.decide("Atlas, Ankara'ya bak", playback: reply), .command("Ankara'ya bak"))
        XCTAssertEqual(BargeInText.decide("Dur!", playback: reply), .stop)
        XCTAssertEqual(BargeInText.decide("Tamam, yeter.", playback: reply), .stop)
        XCTAssertEqual(BargeInText.decide("Hayır, İzmir'i sordum", playback: reply), .command("Hayır, İzmir'i sordum"))
        XCTAssertEqual(BargeInText.decide("bir saniye Atlas bir dakika", playback: reply), .command("bir dakika"))
    }

    func testOtherTalkAndOwnWordsAreIgnored() {
        let reply = "Tamam, Atlas olarak bunu yaptım."
        XCTAssertEqual(BargeInText.decide("tamam Atlas olarak", playback: reply), .ignore)
        XCTAssertEqual(BargeInText.decide("akşam ne yiyelim", playback: "Merhaba."), .ignore)
        XCTAssertEqual(BargeInText.decide("izlediğiniz için teşekkürler", playback: "Merhaba."), .ignore)
        XCTAssertEqual(BargeInText.decide(nil, playback: "Merhaba."), .ignore)
        XCTAssertEqual(BargeInText.decide("[ses belirsiz]", playback: "Merhaba."), .ignore)
    }
}

@MainActor
final class M815WaitingPhraseTests: XCTestCase {
    private func loop(_ speaker: FakeSpeaker, delay: UInt64) -> VoiceLoop {
        let loop = VoiceLoop(listener: FakeListener([nil]), speaker: speaker, respond: { _ in "" }, onEvent: { _ in })
        loop.waitingAfter = 0.05
        loop.respondStreaming = { _, sink in
            sink(.turnStarted)
            try await Task.sleep(nanoseconds: delay * 1_000_000)
            sink(.sentence("Hava güneşli."))
            return "Hava güneşli."
        }
        return loop
    }

    func testASlowAnswerIsAnnouncedOnceAndNotMeasuredAsTheAnswer() async {
        let speaker = FakeSpeaker()
        let l = loop(speaker, delay: 400)
        await l.runConversation(firstCommand: "yarın ne var")
        XCTAssertEqual(speaker.spoken, [VoiceLoop.waitingPhrase, "Hava güneşli."])
        XCTAssertGreaterThan(l.latency.summary("ilk sesli yanıt")?.mean ?? 0, 300)
    }

    func testAFastAnswerSaysNothingExtra() async {
        let speaker = FakeSpeaker()
        await loop(speaker, delay: 0).runConversation(firstCommand: "yarın ne var")
        XCTAssertEqual(speaker.spoken, ["Hava güneşli."])
    }

    func testSilentModeStaysSilent() async {
        let speaker = FakeSpeaker()
        let l = loop(speaker, delay: 200)
        l.voiceMode = .silent
        await l.runConversation(firstCommand: "yarın ne var")
        XCTAssertTrue(speaker.spoken.isEmpty)
    }
}
