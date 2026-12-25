import XCTest
@testable import AtlasCore

final class M93GestureTests: XCTestCase {
    /// Upright hand, palm 0.2. `up` lists the straight fingers; the thumb is tucked in unless told otherwise.
    private func hand(_ up: Set<Int>, thumbOut: Bool = false, x: Double = 0.6, y: Double = 0.4, scale: Double = 1, noise: Double = 0) -> HandPose {
        var p: [HandPose.Joint: HandPoint] = [.wrist: HandPoint(x, y)]
        func put(_ j: HandPose.Joint, _ dx: Double, _ dy: Double) { p[j] = HandPoint(x + dx * scale + noise, y + dy * scale - noise) }
        let fingers: [(HandPose.Joint, HandPose.Joint, HandPose.Joint, Double)] = [
            (.indexBase, .indexMiddle, .indexTip, -0.06), (.middleBase, .middleMiddle, .middleTip, -0.01),
            (.ringBase, .ringMiddle, .ringTip, 0.04), (.littleBase, .littleMiddle, .littleTip, 0.09)]
        for (i, f) in fingers.enumerated() {
            put(f.0, f.3, 0.2)
            put(f.1, f.3 * 1.2, up.contains(i) ? 0.3 : 0.24)
            if up.contains(i) { put(f.2, f.3 * 1.6, 0.42) } else { put(f.2, f.3, 0.16) }
        }
        if thumbOut { put(.thumbTip, -0.24, 0.24) } else { put(.thumbTip, -0.05, 0.17) }
        return HandPose(points: p)
    }

    private func learn(_ pose: HandPose) -> Result<HandTemplate, HandTemplate.Problem> { HandTemplate.learn(Array(repeating: pose, count: 25)) }

    private func play(_ r: inout AirDeckRecognizer, _ pose: HandPose?, _ seconds: Double, _ t: inout Double, speaking: Bool = false) -> [AirDeckRecognizer.Event] {
        var events: [AirDeckRecognizer.Event] = []
        for _ in 0..<Int((seconds * 15).rounded()) { t += 1.0 / 15; events += r.feed(pose, now: t, speaking: speaking) }
        return events
    }

    private func move(_ r: inout AirDeckRecognizer, from: Double, to: Double, _ seconds: Double, _ t: inout Double) -> [AirDeckRecognizer.Event] {
        var events: [AirDeckRecognizer.Event] = []
        let n = Int(seconds * 15)
        for i in 1...n { t += 1.0 / 15; events += r.feed(hand([0, 1, 2, 3], x: from + (to - from) * Double(i) / Double(n)), now: t) }
        return events
    }

    func testThumbUpAndHornsCanBeTaughtButReservedShapesCannot() throws {
        _ = try learn(hand([], thumbOut: true)).get()
        _ = try learn(hand([0, 3])).get()
        for taken in [hand([0, 1, 2, 3], thumbOut: true), hand([]), hand([0, 1])] { XCTAssertEqual(learn(taken), .failure(.reserved)) }
        XCTAssertEqual(HandTemplate.learn([]), .failure(.unseen))
        let mixed = (0..<24).map { $0 % 2 == 0 ? hand([0, 3]) : hand([], thumbOut: true) }
        XCTAssertEqual(HandTemplate.learn(mixed), .failure(.unsteady))
    }

    func testTemplateIgnoresDistanceAndPlaceButNotShape() throws {
        let horns = try learn(hand([0, 3])).get()
        XCTAssertTrue(horns.matches(hand([0, 3], x: 0.9, y: 0.2, scale: 0.6)))
        for other in [hand([]), hand([], thumbOut: true), hand([0]), hand([0, 1]), hand([0, 1, 2, 3])] { XCTAssertFalse(horns.matches(other)) }
        let thumb = try learn(hand([], thumbOut: true)).get()
        XCTAssertFalse(thumb.matches(hand([])))
        XCTAssertFalse(thumb.matches(hand([0])))
    }

    func testTaughtGestureFiresOncePerHold() throws {
        var r = AirDeckRecognizer(), t = 0.0
        r.template = try learn(hand([], thumbOut: true)).get()
        XCTAssertEqual(play(&r, hand([], thumbOut: true), 2, &t), [.taught])
        XCTAssertEqual(play(&r, nil, 1, &t), [])
        XCTAssertEqual(play(&r, hand([], thumbOut: true), 0.3, &t), [])
        XCTAssertEqual(play(&r, hand([]), 0.5, &t), [])
        XCTAssertEqual(play(&r, hand([], thumbOut: true), 1, &t), [.taught])
        // The ring still opens as before.
        XCTAssertEqual(play(&r, hand([0, 1, 2, 3]), 1, &t), [.opened])
    }

    func testSweepTurnsOneSlideAndTheWayBackDoesNot() {
        var r = AirDeckRecognizer(), t = 0.0
        r.presenting = true
        XCTAssertEqual(play(&r, hand([0, 1, 2, 3], x: 0.4), 2, &t), [], "no ring during a talk")
        XCTAssertEqual(move(&r, from: 0.4, to: 0.95, 0.4, &t), [.swiped(next: true)])
        XCTAssertEqual(move(&r, from: 0.95, to: 0.4, 0.4, &t), [])
        XCTAssertEqual(play(&r, hand([0, 1, 2, 3], x: 0.4), 0.8, &t), [])
        XCTAssertEqual(move(&r, from: 0.4, to: 0.95, 0.4, &t), [.swiped(next: true)])
        XCTAssertEqual(play(&r, nil, 1, &t), [])
        XCTAssertEqual(play(&r, hand([0, 1, 2, 3], x: 0.95), 0.3, &t), [])
        XCTAssertEqual(move(&r, from: 0.95, to: 0.4, 0.4, &t), [.swiped(next: false)])
    }

    func testTalkingWithTheHandsDoesNotTurnSlides() {
        var r = AirDeckRecognizer(), t = 0.0
        r.presenting = true
        XCTAssertEqual(move(&r, from: 0.3, to: 1.0, 3, &t), [], "slow drift")
        _ = play(&r, nil, 1, &t) // the hand leaves; the next one starts elsewhere
        XCTAssertEqual(move(&r, from: 0.6, to: 0.8, 0.3, &t), [], "short move")
    }

    func testSlideWordsAndScripts() {
        XCTAssertEqual(SlideCommand.parse("Atlas, sonraki slayt"), .next)
        XCTAssertEqual(SlideCommand.parse("Sunum modunu aç."), .modeOn)
        XCTAssertNil(SlideCommand.parse("sonraki şarkı"))
        XCTAssertNotNil(SlideCommand.script(bundle: "com.apple.iWork.Keynote", next: true))
        XCTAssertNotNil(SlideCommand.script(bundle: "com.microsoft.Powerpoint", next: false))
        XCTAssertNil(SlideCommand.script(bundle: "com.brave.Browser", next: true))
    }
}
