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

final class PlaybackInterruptionTests: XCTestCase {
    private func signal(_ count: Int, seed: Int, amplitude: Float) -> [Float] {
        var state = seed
        return (0..<count).map { _ in
            state = (state * 48271) % 2147483647
            return (Float(state) / 1073741824 - 1) * amplitude
        }
    }

    private func makeReference(_ samples: [Float]) throws -> PlaybackReference {
        try XCTUnwrap(PlaybackReference(wav: WAVEncoder.pcm16(samples: samples, sampleRate: 16000)))
    }

    func testQuietCallAcrossConsonantGapNominatesCandidate() throws {
        let ref = try makeReference(signal(16000, seed: 42, amplitude: 0.5))
        var gate = SpeechInterruption()
        let frame = signal(160, seed: 846, amplitude: 0.018)
        let silence = Array(repeating: Float.zero, count: 160)
        var firstHit: Int?
        for index in 0..<12 {
            let audio = (3...4).contains(index) ? silence : frame
            if gate.pushSpeaking(audio, floor: 0.001, reference: ref, position: 0.7 + Double(index)/100) {
                XCTAssertNil(firstHit)
                firstHit = index
            }
        }
        XCTAssertEqual(firstHit, 7)
        XCTAssertTrue(gate.pending)
        gate.resetMonitor()
        let handedOff = gate.take()
        XCTAssertEqual(handedOff.count, 1920)
        XCTAssertEqual(Array(handedOff.prefix(160)), frame)
        XCTAssertTrue(gate.take().isEmpty)
    }

    func testDelayedSpeakerAudioDoesNotStopItself() throws {
        let output = signal(32000, seed: 123, amplitude: 0.4)
        let ref = try makeReference(output)
        var gate = SpeechInterruption()
        for i in 0..<120 {
            let start = i*160
            let echo = output[start..<(start+160)].map { -0.15 * $0 }
            let position = Double(start+160) / 16000 + 0.072
            XCTAssertFalse(gate.pushSpeaking(echo, floor: 0.001, reference: ref, position: position))
        }
        XCTAssertFalse(gate.pending)
        let speech = signal(1600, seed: 602, amplitude: 0.06)
        XCTAssertTrue(gate.pushSpeaking(speech, floor: 0.001, reference: ref, position: 1.372))
    }

    func testLoudClickInLargeCallbackDoesNotCutPlayback() throws {
        var input = Array(repeating: Float.zero, count: 2048)
        input[450] = 1
        var gate = SpeechInterruption()
        let ref = try makeReference(signal(16000, seed: 38, amplitude: 0.4))
        XCTAssertFalse(gate.pushSpeaking(input, floor: 0.001, reference: ref, position: 0.7))
    }

    func testSpokenNameGoesQuietOnlyDuringReply() {
        XCTAssertTrue(SpeechInterruption.discard("Atlas!", playback: "Uzun bir yanıt."))
        XCTAssertFalse(SpeechInterruption.discard("Atlas!", playback: ""))
        XCTAssertFalse(SpeechInterruption.discard("Atlas, saat kaç?", playback: "Uzun bir yanıt."))
        XCTAssertEqual(WakeWord.parse("Atlas!"), .wakeOnly)
    }

    func testUnsupportedAudioUsesConservativeGate() {
        XCTAssertNil(PlaybackReference(wav: Data([1,2,3])))
        let wav = WAVEncoder.pcm16(samples: [0.1, 0.2], sampleRate: 16000)
        XCTAssertNil(PlaybackReference(wav: wav.dropLast()))
        var gate = SpeechInterruption()
        XCTAssertFalse(gate.pushSpeaking([Float](repeating: 0.003, count: 3200), floor: 0.001, reference: nil, position: 0))
        XCTAssertTrue(gate.pushSpeaking([Float](repeating: 0.03, count: 1600), floor: 0.001, reference: nil, position: 0))
    }
}

extension MicrophoneRecoveryTests {
    func testLostInputRetriesAndMuteKeepsTapAlive() {
        var retry = InputRecovery()
        XCTAssertFalse(retry.shouldReconnect(.silent))
        XCTAssertFalse(retry.shouldReconnect(.receiving))
        XCTAssertFalse(retry.shouldReconnect(.waiting))
        XCTAssertTrue(retry.shouldReconnect(.stalled))
        XCTAssertEqual((0..<7).map { _ in retry.nextDelay() }, [0.4, 1, 2, 4, 8, 8, 8])
        retry.connected()
        XCTAssertEqual(retry.nextDelay(), 0.4)
    }
}

extension MicrophoneRecoveryTests {
    func testAudioReceiptDoesNotDependOnUIAndIsIsolatedPerTap() {
        let first = InputHeartbeat(now: 0)
        DispatchQueue.global().sync {
            for i in 1...100 { first.observe(rms: 0.002, now: Double(i)/10) }
        }
        XCTAssertEqual(first.state(at: 10.2), .receiving)
        let newTap = InputHeartbeat(now: 10.2)
        first.observe(rms: 0.01, now: 12)
        XCTAssertEqual(newTap.state(at: 13.5), .stalled)
        newTap.observe(rms: 0.002, now: 13.6)
        XCTAssertEqual(newTap.state(at: 13.7), .receiving)
    }
}

extension ListeningRegressionTests {
    func testMusicBedAndSpeechOverIt() {
        var activity = VoiceActivity()
        for i in 0..<80 {
            XCTAssertEqual(activity.feed(rms:i % 3 == 0 ? 0.015 : 0.011, duration:0.02,music:true),.none)
        }
        let onset = (0..<15).map { _ in activity.feed(rms:0.045,duration:0.02,music:true) }
        XCTAssertEqual(onset.filter { $0 == .started }.count,1)
        let tail = (0..<28).map { _ in activity.feed(rms:0.012,duration:0.02,music:true) }
        XCTAssertEqual(tail.filter { $0 == .ended }.count,1)
    }

    func testPromptLeakCannotBecomeAChatTurn() {
        XCTAssertNil(TranscriptFilter.clean("İngilizce karışık konuşma."))
        XCTAssertNil(TranscriptFilter.clean("Atlas, İngilizce karışık konuşma."))
        XCTAssertNil(TranscriptFilter.clean("İngilizce karışık."))
        XCTAssertNil(TranscriptFilter.clean("İngilizce karışık!"))
        XCTAssertNil(TranscriptFilter.clean("Atlas, İngilizce karışık."))
        XCTAssertNotNil(TranscriptFilter.clean("Türkçe ve İngilizce karışık konuşabilir miyiz?"))
        XCTAssertNotNil(TranscriptFilter.clean("Eline sağlık."))
    }
}

extension PlaybackInterruptionTests {
    func testLoudAudioMustPassWakeVerification() {
        var gate = SpeechInterruption()
        let burst = [Float](repeating: 0.05, count: 1600)
        XCTAssertTrue(gate.pushSpeaking(burst, floor: 0.001, reference: nil, position: 0))
        XCTAssertNil(gate.verificationWindow)
        _ = gate.pushSpeaking(Array(repeating: 0, count: 9920), floor: 0.001, reference: nil, position: 0)
        XCTAssertEqual(gate.verificationWindow?.count, 11520)
        let answer = "İyiyim, teşekkür ederim. Sen nasılsın?"
        for noise in [nil, "", "Sen nasılsın?", "İngilizce karışık konuşma.", "Frost.", "Rastafari"] as [String?] {
            XCTAssertFalse(SpeechInterruption.confirmsWake(noise, playback:answer))
        }
        XCTAssertFalse(SpeechInterruption.confirmsWake("Atlas", playback:"Ben Atlas, buradayım."))
        XCTAssertFalse(SpeechInterruption.confirmsWake("Atlas dur", playback:"Atlas, dur diyebilirsin."))
        XCTAssertTrue(SpeechInterruption.confirmsWake("Atlas!", playback:answer))
        XCTAssertTrue(SpeechInterruption.confirmsWake("Atlas, dur.", playback:answer))
        XCTAssertEqual(gate.take().count,11520)
        XCTAssertNil(gate.verificationWindow)
    }
}

final class WakePreviewTests: XCTestCase {
    private func preview(music: Bool = false) -> WakePreview {
        var gate = WakePreview()
        for _ in 0..<19 {
            XCTAssertEqual(gate.feed(rms:0.08,duration:0.02,ambient:0.003,music:music),.wait)
        }
        var starts = 0
        for _ in 0..<9 {
            if gate.feed(rms:music ? 0.019 : 0.001,duration:0.02,ambient:0.003,music:music) == .decode { starts += 1 }
        }
        XCTAssertEqual(starts,1)
        return gate
    }

    func testStandaloneWakeCanFinishWithoutWaitingForFullVAD() {
        for music in [false,true] {
            var gate = preview(music:music)
            XCTAssertEqual(gate.decoded("Atlas!"),.wait)
            var elapsed = 0.18
            while elapsed < 0.4 {
                let action = gate.feed(rms:music ? 0.019 : 0.001,duration:0.02,ambient:0.003,music:music)
                elapsed += 0.02
                if action == .accept { break }
            }
            XCTAssertGreaterThanOrEqual(elapsed,0.24)
            XCTAssertLessThan(elapsed,0.30)
        }
    }

    func testCommandContinuesBeforeOrAfterDecode() {
        for early in [true,false] {
            var gate = preview()
            if early { XCTAssertEqual(gate.decoded("Atlas"),.wait) }
            XCTAssertEqual(gate.feed(rms:0.06,duration:0.02,ambient:0.003,music:false),.wait)
            XCTAssertEqual(gate.feed(rms:0.07,duration:0.02,ambient:0.003,music:false),.discard)
            XCTAssertEqual(gate.decoded("Atlas"),.wait)
            for _ in 0..<40 {
                XCTAssertEqual(gate.feed(rms:0,duration:0.02,ambient:0.003,music:false),.wait)
            }
        }
    }

    func testNoiseEchoUncertaintyAndPartialCommandCannotTriggerEarlyWake() {
        for heard in [nil,"Efendim?","İngilizce karışık konuşma.","Atlas, müzik","[ses belirsiz]","Atlaslı"] as [String?] {
            var gate = preview()
            XCTAssertEqual(gate.decoded(heard),.wait)
            for _ in 0..<32 { XCTAssertEqual(gate.feed(rms:0,duration:0.02,ambient:0.003,music:false),.wait) }
        }
        var silent = WakePreview()
        for _ in 0..<100 { XCTAssertEqual(silent.feed(rms:0,duration:0.02,ambient:0.003,music:false),.wait) }
    }

    func testDelayedConfirmationAndNewUtterancesDoNotShareState() {
        for _ in 0..<100 {
            var gate = preview()
            for _ in 0..<9 { _ = gate.feed(rms:0,duration:0.02,ambient:0.003,music:false) }
            XCTAssertEqual(gate.decoded("Atlas"),.accept)
            gate = WakePreview()
            XCTAssertEqual(gate.decoded("Atlas"),.wait)
        }
    }

    func testWakeOnlyRequestAndTiming() {
        let preview = WhisperRequest.transcribe(wav:Data(),port:5592,preview:true)
        XCTAssertEqual(preview.value(forHTTPHeaderField:"X-Atlas-Wake"),"1")
        XCTAssertEqual(preview.timeoutInterval,2)
        XCTAssertNil(WhisperRequest.transcribe(wav:Data(),port:5592).value(forHTTPHeaderField:"X-Atlas-Wake"))
        let time = WakeTiming(lastVoice:10,decoding:10.15,recognized:10.32)
        XCTAssertEqual(time.label(started:10.34),"Ses sonu 150 · Tanıma 170 · Yanıt 20 ms")
        XCTAssertNil(time.label(started:9))
        XCTAssertNil(time.label(started:.nan))
        let wav = WAVEncoder.pcm16(samples:[.nan,.infinity,-.infinity],sampleRate:16000)
        XCTAssertEqual(Array(wav.suffix(6)),[0,0,0,0,0,0])
    }
}
