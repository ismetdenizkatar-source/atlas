import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class TranscriptFilterTests: XCTestCase {
    func testHallucinationsDropped() {
        for junk in ["Altyazı M.K.", " altyazı: deneme ", "İzlediğiniz için teşekkürler.", "Abone olmayı unutmayın!",
                     "Thanks for watching!", "...", "♪ ♪", "", "  "] {
            XCTAssertNil(TranscriptFilter.clean(junk), junk)
        }
    }

    func testRealSpeechKept() {
        XCTAssertEqual(TranscriptFilter.clean("  Atlas, Johnny Cash'ten Hurt'ü çal. "), "Atlas, Johnny Cash'ten Hurt'ü çal.")
        XCTAssertEqual(TranscriptFilter.clean("Teşekkürler."), "Teşekkürler.")
    }
}

final class VoiceActivityTests: XCTestCase {
    private func run(_ steps: [(Float, Int)], _ activity: inout VoiceActivity) -> [VoiceActivity.Event] {
        var events: [VoiceActivity.Event] = []
        for (rms, count) in steps {
            for _ in 0..<count {
                let event = activity.feed(rms: rms, duration: 0.05)
                if event != .none { events.append(event) }
            }
        }
        return events
    }

    func testSpeechStartsAndEndsAfterSilence() {
        var activity = VoiceActivity()
        let events = run([(0.003, 20), (0.08, 20), (0.003, 20)], &activity)
        XCTAssertEqual(events, [.started, .ended])
    }

    func testShortPauseDoesNotEnd() {
        var activity = VoiceActivity()
        let events = run([(0.003, 10), (0.08, 10), (0.003, 6), (0.08, 10), (0.003, 20)], &activity)
        XCTAssertEqual(events, [.started, .ended])
    }

    func testClickIsNotSpeech() {
        var activity = VoiceActivity()
        XCTAssertEqual(run([(0.003, 10), (0.2, 1), (0.003, 30)], &activity), [])
    }

    func testNoisyRoomRaisesThreshold() {
        var activity = VoiceActivity()
        // A steady fan at 0.02 becomes the noise floor; it must not count as speech.
        XCTAssertEqual(run([(0.02, 200)], &activity), [])
        XCTAssertEqual(run([(0.12, 10), (0.02, 30)], &activity), [.started, .ended])
    }

    func testLongSpeechIsCut() {
        var activity = VoiceActivity()
        let events = run([(0.08, 500)], &activity)
        XCTAssertEqual(events.first, .started)
        XCTAssertTrue(events.contains(.ended))
    }
}

final class WhisperIOTests: XCTestCase {
    func testWAVHeader() {
        let wav = WAVEncoder.pcm16(samples: [0, 1, -1, 2], sampleRate: 16000)
        XCTAssertEqual(wav.count, 44 + 8)
        XCTAssertEqual(String(decoding: wav[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
        let rate = wav[24..<28].enumerated().reduce(0) { $0 | (Int($1.element) << (8 * $1.offset)) }
        XCTAssertEqual(rate, 16000)
        let samples = stride(from: 44, to: 52, by: 2).map { Int16(bitPattern: UInt16(wav[$0]) | UInt16(wav[$0 + 1]) << 8) }
        XCTAssertEqual(samples, [0, 32767, -32767, 32767])
    }

    func testTranscribeRequestAndParse() {
        let request = WhisperRequest.transcribe(wav: Data([1, 2, 3]), port: 5592)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:5592/transcribe")
        XCTAssertEqual(request.httpBody, Data([1, 2, 3]))
        XCTAssertEqual(WhisperRequest.parse(Data(#"{"text":" Atlas, saat kaç? "}"#.utf8)), "Atlas, saat kaç?")
        XCTAssertNil(WhisperRequest.parse(Data("oops".utf8)))
    }

    func testModelsAndMarker() {
        XCTAssertEqual(WhisperModel.turbo.repo, "mlx-community/whisper-large-v3-turbo")
        XCTAssertEqual(WhisperModel.small.repo, "mlx-community/whisper-small-mlx")
        let paths = PiperPaths(base: URL(fileURLWithPath: "/b"))
        XCTAssertEqual(paths.whisperMarker(.turbo).path, "/b/whisper-turbo.ok")
        XCTAssertTrue(paths.isWhisperInstalled(.turbo, fileExists: { ["/b/venv/bin/python", "/b/whisper-turbo.ok"].contains($0) }))
        XCTAssertFalse(paths.isWhisperInstalled(.small, fileExists: { ["/b/venv/bin/python", "/b/whisper-turbo.ok"].contains($0) }))
        XCTAssertEqual(paths.hfHome.path, "/b/hf")
    }

    func testListenSettings() {
        let suite = "atlas-listen-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = Settings(defaults: defaults, secrets: MemorySecretStore())
        XCTAssertEqual(settings.whisperModel, .turbo)
        XCTAssertTrue(settings.listenOnLaunch)
        settings.whisperModel = .small
        settings.listenOnLaunch = false
        let again = Settings(defaults: defaults, secrets: MemorySecretStore())
        XCTAssertEqual(again.whisperModel, .small)
        XCTAssertFalse(again.listenOnLaunch)
    }

    func testMusicLibraryTool() {
        let tools = ToolCatalog.definitions(timeZone: .current, includeExpert: false)
        let library = tools.first { $0["name"]?.stringValue == "muzik_kutuphane" }
        XCTAssertNotNil(library?["input_schema"]?["properties"]?["icerik"])
        XCTAssertTrue(ToolCatalog.names.contains("muzik_kutuphane"))
        let music = tools.first { $0["name"]?.stringValue == "muzik" }
        XCTAssertNotNil(music?["input_schema"]?["properties"]?["playlist"])
    }
}

final class ListeningRegressionTests: XCTestCase {
    func testRejectsRepeatedAudioWithoutDeletingRealUtterances() {
        XCTAssertNil(TranscriptFilter.clean("Yüzü, " + String(repeating:"yüzü, ",count:65)))
        XCTAssertNil(TranscriptFilter.clean("Atlas, müzik aç. " + String(repeating:"bir iki! ",count:7)))
        XCTAssertNotNil(TranscriptFilter.clean("Evet. Evet. Evet."))
        XCTAssertNotNil(TranscriptFilter.clean("Ben yüzü demedim."))
        XCTAssertNotNil(TranscriptFilter.clean("Yüzü"))
        XCTAssertEqual(M6.mediaCommand("Benim müzik açar mısın?", recent:false),"cal")
    }
}

final class InterruptionTests: XCTestCase {
    func testClickThenSpeechPreservesOnsetExactlyOnce() {
        var gate = SpeechInterruption()
        func feed(_ level: Float) -> Bool {
            gate.push(Array(repeating: level, count: 800), rms: level, floor: 0.01, echoControl: true)
        }
        XCTAssertFalse(feed(0.18))
        for _ in 0..<10 { XCTAssertFalse(feed(0.002)) }
        XCTAssertFalse(feed(0.05))
        XCTAssertFalse(feed(0.06))
        XCTAssertTrue(feed(0.07))
        gate.resetMonitor()
        XCTAssertFalse(feed(0.08))
        let audio = gate.take()
        XCTAssertEqual(audio.count, 7200)
        XCTAssertEqual(Array(audio.suffix(3200).prefix(800)), Array(repeating: Float(0.05), count: 800))
        XCTAssertTrue(gate.take().isEmpty)
        var vad = VoiceActivity()
        vad.resumeSpeech()
        XCTAssertEqual(vad.feed(rms: 0, duration: 0.56), .ended)
    }

    func testRejectsPlaybackAndStopPhrasesOnlyDuringHandoff() {
        let reply = "İstanbul için hava durumuna baktım."
        XCTAssertTrue(SpeechInterruption.discard("hava durumuna baktım", playback: reply))
        XCTAssertTrue(SpeechInterruption.discard("Atlas, dur!", playback: reply))
        XCTAssertFalse(SpeechInterruption.discard("Müziği durdur.", playback: reply))
        XCTAssertFalse(SpeechInterruption.discard("Peki ya Ankara?", playback: reply))
    }

    func testVerifiedPlaybackShortcutSkipsCompoundRequests() {
        XCTAssertTrue(M6.singlePlayback("God Is a Weapon çalar mısın?"))
        XCTAssertFalse(M6.singlePlayback("Hurt çal ve sonra Brave aç."))
    }
}

final class MicrophoneRecoveryTests: XCTestCase {
    func testStalledStreamAndReconnect() {
        var health = MicrophoneHealth(now: 0)
        XCTAssertEqual(health.state(at: 0), .waiting)
        XCTAssertEqual(health.state(at: 3.1), .stalled)
        health.observe(rms: 0.001, now: 3.2)
        XCTAssertEqual(health.state(at: 3.3), .receiving)
        XCTAssertEqual(health.state(at: 6.3), .stalled)
        health.observe(rms: 0.005, now: 6.4)
        XCTAssertEqual(health.state(at: 6.4), .receiving)
    }

    func testDigitalSilenceIsNotAReadyMicrophone() {
        var health = MicrophoneHealth(now: 0)
        for i in 0...5 { health.observe(rms: 0, now: Double(i)) }
        XCTAssertEqual(health.state(at: 5), .silent)
        health.observe(rms: 0.0002, now: 5.1)
        XCTAssertEqual(health.state(at: 5.1), .receiving)
    }

    func testQuietShortCallAfterAmbientNoise() {
        var activity = VoiceActivity()
        for _ in 0..<25 { XCTAssertEqual(activity.feed(rms: 0.0008, duration: 0.02), .none) }
        let frames = (0..<10).map { _ in activity.feed(rms: 0.006, duration: 0.02) }
        XCTAssertEqual(frames.filter { $0 == .started }.count, 1)
        XCTAssertEqual(activity.feed(rms: 0.0008, duration: 0.56), .ended)
    }

    func testClickAndQuietRoomDoNotActivate() {
        var activity = VoiceActivity()
        for i in 0..<150 {
            XCTAssertEqual(activity.feed(rms: i == 70 ? 0.18 : 0.0008, duration: 0.02), .none)
        }
    }
}
