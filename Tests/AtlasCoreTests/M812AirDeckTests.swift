import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M812PersonaAndToneTests: XCTestCase {
    func testPersonaCoversTheFullList() {
        let p = Persona.systemPrompt(userName: "Deniz", now: Date(), timeZone: .current, spoken: false)
        for needle in ["espri yapabilirsin", "anladığını kendi sözleriyle", "son kararı kullanıcıya bırak", "Gereksiz özür dileme",
                       "ikinci bağımsız kaynakla", "eskiyse eski olduğunu belirt", "AirDeck"] {
            XCTAssertTrue(p.contains(needle), needle)
        }
    }

    func testToneChangesOnlyWhenChosen() throws {
        func body(_ tone: VoiceTone) throws -> JSONValue {
            let request = PiperRequest.synthesize(text: "Merhaba", voice: .dfki, speed: .normal, tone: tone, port: 5591)
            return try JSONDecoder().decode(JSONValue.self, from: try XCTUnwrap(request.httpBody))
        }
        XCTAssertNil(try body(.natural)["noise_scale"])
        let calm = try XCTUnwrap(try body(.calm)["noise_scale"]?.doubleValue), lively = try XCTUnwrap(try body(.lively)["noise_scale"]?.doubleValue)
        XCTAssertLessThan(calm, lively)
        let s = Settings(defaults: UserDefaults(suiteName: "tone-\(UUID().uuidString)")!, secrets: MemorySecretStore())
        XCTAssertEqual(s.tone, .natural)
        s.tone = .lively
        XCTAssertEqual(s.tone, .lively)
    }
}

final class M812AirDeckTests: XCTestCase {
    /// A simple upright hand: palm length 0.2, fingers extended or curled back to the palm.
    private func hand(_ shape: HandPose.Shape, x: Double = 0.6, y: Double = 0.4, scale: Double = 1) -> HandPose {
        var p: [HandPose.Joint: HandPoint] = [.wrist: HandPoint(x, y)]
        func put(_ j: HandPose.Joint, _ dx: Double, _ dy: Double) { p[j] = HandPoint(x + dx * scale, y + dy * scale) }
        let fingers: [(HandPose.Joint, HandPose.Joint, HandPose.Joint, Double)] = [
            (.indexBase, .indexMiddle, .indexTip, -0.06), (.middleBase, .middleMiddle, .middleTip, -0.01),
            (.ringBase, .ringMiddle, .ringTip, 0.04), (.littleBase, .littleMiddle, .littleTip, 0.09)]
        for (base, middle, tip, dx) in fingers {
            put(base, dx, 0.2)
            put(middle, dx * 1.2, 0.3)
            if shape == .open { put(tip, dx * 1.6, 0.42) }
            else if shape == .fist { put(tip, dx, 0.18) }
            else { put(tip, dx, tip == .indexTip ? 0.42 : 0.18) }
        }
        put(.thumbTip, -0.15, 0.2)
        return HandPose(points: p)
    }

    /// Feeds the same pose at 15 frames per second.
    private func play(_ r: inout AirDeckRecognizer, _ pose: HandPose?, _ seconds: Double, _ t: inout Double, speaking: Bool = false) -> [AirDeckRecognizer.Event] {
        var events: [AirDeckRecognizer.Event] = []
        for _ in 0..<Int(seconds * 15) { t += 1.0 / 15; events += r.feed(pose, now: t, speaking: speaking) }
        return events
    }

    func testShapes() {
        XCTAssertEqual(hand(.open).shape, .open)
        XCTAssertEqual(hand(.fist).shape, .fist)
        XCTAssertEqual(hand(.other).shape, .other)
        XCTAssertEqual(HandPose(points: [:]).shape, .other)
        XCTAssertEqual(hand(.open, scale: 0.5).shape, .open)
    }

    func testPalmOpensTheRingAndAFistSelectsTheSide() {
        var r = AirDeckRecognizer(), t = 0.0
        XCTAssertEqual(play(&r, hand(.open), 1, &t), [.opened])
        XCTAssertEqual(play(&r, hand(.open, x: 0.85), 0.3, &t), [.moved(.right)])
        XCTAssertEqual(play(&r, hand(.fist, x: 0.85), 0.3, &t), [.selected(.right)])
        XCTAssertEqual(play(&r, hand(.open, x: 0.6), 0.3, &t), [.moved(.center)])
        XCTAssertEqual(play(&r, hand(.fist, x: 0.6), 0.3, &t), [.selected(.center)])
    }

    func testAllFourSides() {
        for (dx, dy, slot) in [(0.25, 0.0, AirDeckSlot.right), (-0.25, 0, .left), (0, 0.25, .up), (0, -0.25, .down)] {
            var r = AirDeckRecognizer(), t = 0.0
            _ = play(&r, hand(.open), 1, &t)
            XCTAssertEqual(play(&r, hand(.open, x: 0.6 + dx, y: 0.4 + dy), 0.2, &t), [.moved(slot)])
        }
    }

    func testNothingHappensWithoutOpeningFirst() {
        var r = AirDeckRecognizer(), t = 0.0
        XCTAssertTrue(play(&r, hand(.fist), 3, &t).isEmpty)
        XCTAssertTrue(play(&r, hand(.other), 3, &t).isEmpty)
        XCTAssertTrue(play(&r, hand(.open, scale: 0.3), 3, &t).isEmpty) // far away
        XCTAssertTrue(play(&r, hand(.open), 0.4, &t).isEmpty) // too short
    }

    func testAWavingHandDoesNotOpen() {
        var r = AirDeckRecognizer(), t = 0.0
        var events: [AirDeckRecognizer.Event] = []
        for i in 0..<60 { events += play(&r, hand(.open, x: i % 2 == 0 ? 0.4 : 0.7), 0.21, &t) }
        XCTAssertTrue(events.isEmpty)
    }

    func testHeldFistRepeatsForVolume() {
        var r = AirDeckRecognizer(), t = 0.0
        _ = play(&r, hand(.open), 1, &t)
        _ = play(&r, hand(.open, y: 0.65), 0.2, &t)
        let events = play(&r, hand(.fist, y: 0.65), 1.5, &t)
        XCTAssertEqual(events.first, .selected(.up))
        XCTAssertGreaterThanOrEqual(events.filter { $0 == .repeated(.up) }.count, 2)
        XCTAssertTrue(AirDeckAction.louder.repeats)
        XCTAssertFalse(AirDeckAction.next.repeats)
    }

    func testPalmSilencesAtlasWhileItSpeaksAndDoesNotOpenTheRing() {
        var r = AirDeckRecognizer(), t = 0.0
        XCTAssertEqual(play(&r, hand(.open), 1, &t, speaking: true), [.stop])
        XCTAssertTrue(play(&r, hand(.open), 2, &t).isEmpty) // same palm still up
        XCTAssertTrue(play(&r, nil, 1.5, &t).isEmpty)
        XCTAssertEqual(play(&r, hand(.open), 1, &t), [.opened])
    }

    func testRingClosesWhenTheHandLeavesOrRests() {
        var r = AirDeckRecognizer(), t = 0.0
        _ = play(&r, hand(.open), 1, &t)
        XCTAssertEqual(play(&r, nil, 1.5, &t), [.closed])
        _ = play(&r, hand(.open), 1, &t)
        XCTAssertEqual(play(&r, hand(.open), 9, &t), [.closed]) // and it does not reopen by itself
        XCTAssertFalse(r.isOpen)
    }

    func testAShortDropoutKeepsTheRing() {
        var r = AirDeckRecognizer(), t = 0.0
        _ = play(&r, hand(.open), 1, &t)
        XCTAssertTrue(play(&r, nil, 0.4, &t).isEmpty)
        XCTAssertTrue(r.isOpen)
    }

    func testMappingIsPersonalAndOffByDefault() {
        let s = Settings(defaults: UserDefaults(suiteName: "m812-\(UUID().uuidString)")!, secrets: MemorySecretStore())
        XCTAssertFalse(s.airDeck)
        XCTAssertEqual(s.airDeckAction(.up), .louder)
        s.setAirDeckAction(.talk, for: .up)
        XCTAssertEqual(s.airDeckAction(.up), .talk)
        XCTAssertEqual(s.airDeckAction(.left), .previous)
    }
}
