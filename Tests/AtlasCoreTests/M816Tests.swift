import XCTest
@testable import AtlasCore

final class M816EchoTests: XCTestCase {
    private func noise(_ n: Int, _ seed: UInt64, _ amp: Float) -> [Float] {
        var s = seed
        return (0..<n).map { _ in s = s &* 6364136223846793005 &+ 1442695040888963407; return (Float(s >> 40) / Float(1 << 24) - 0.5) * 2 * amp }
    }
    private func power(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { $0 + $1 * $1 } / Float(x.count) }

    func testOwnVoiceIsRemovedAndTheUserStays() throws {
        let canceller = EchoCanceller(), total = 16_000 * 4
        let own = noise(total, 1, 0.2), user = noise(total, 9, 0.02)
        // The room: 45 ms later, two reflections.
        func echo(_ i: Int) -> Float { (i >= 720 ? own[i - 720] * 0.4 : 0) + (i >= 900 ? own[i - 900] * 0.2 : 0) + (i >= 1400 ? own[i - 1400] * -0.1 : 0) }
        var out: [Float] = []
        for start in stride(from: 0, to: total, by: 320) {
            let range = start..<(start + 320)
            let mic = range.map { echo($0) + ($0 >= 48_000 ? user[$0] : 0) }
            out += canceller.process(mic, reference: Array(own[range]))
        }
        let quiet = power(out[40_000..<48_000]), loud = power((40_000..<48_000).map(echo)[...])
        XCTAssertLessThan(quiet, loud * 0.03) // at least 15 dB
        XCTAssertGreaterThan(try XCTUnwrap(canceller.reduction), 8)
        let kept = power(out[52_000..<64_000]), spoken = power(user[52_000..<64_000])
        XCTAssertGreaterThan(kept, spoken * 0.5)
        XCTAssertLessThan(kept, spoken * 2.5)
    }

    func testWithoutOwnVoiceNothingChangesAndBadInputIsSafe() {
        let c = EchoCanceller(), mic = noise(320, 3, 0.1)
        XCTAssertEqual(c.process(mic, reference: [Float](repeating: 0, count: 320)), mic)
        XCTAssertEqual(c.process(mic, reference: []), mic)
        XCTAssertTrue(c.process([.nan] + mic.dropFirst(), reference: noise(320, 4, 0.3)).allSatisfy(\.isFinite))
        XCTAssertNil(c.reduction)
    }

    func testReportHoldsOnlyCounts() {
        var s = BargeInStats()
        XCTAssertTrue(s.report(reduction: nil).contains("algılanmadı"))
        s.lowered = 3; s.checked = 2; s.accepted = 1
        XCTAssertTrue(s.report(reduction: 14.2).contains("kabul 1"))
        XCTAssertTrue(s.report(reduction: 14.2).contains("14 dB"))
    }
}

final class M816SongTests: XCTestCase {
    func testCaseEndingsAndMisheardFirstLetters() {
        XCTAssertEqual(M6.songVariants("pompalamasyonu").first?.query, "pompalamasyon")
        XCTAssertEqual(M6.songVariants("pompalamasyonu").first?.sure, true)
        XCTAssertEqual(M6.songVariants("Kuzu Kuzu'yu").first?.query, "Kuzu Kuzu")
        XCTAssertEqual(M6.songVariants("bombalamasyon").map(\.query), ["pombalamasyon"])
        XCTAssertEqual(M6.songVariants("bombalamasyon").first?.sure, false)
        XCTAssertTrue(M6.songVariants("Adele").allSatisfy { !$0.sure })
        XCTAssertTrue(M6.songVariants("").isEmpty)
    }

    func testPlaylistWordsAreNotSongs() {
        XCTAssertTrue(WakeWord.mentionsPlaylist("taç emojisi"))
        XCTAssertFalse(WakeWord.mentionsPlaylist("pompalamasyon"))
    }
}

final class M816ListTests: XCTestCase {
    private func hand(_ shape: HandPose.Shape, x: Double = 0.6, y: Double = 0.5, up: Set<Int>? = nil) -> HandPose {
        var p: [HandPose.Joint: HandPoint] = [.wrist: HandPoint(x, y)]
        let fingers: [(HandPose.Joint, HandPose.Joint, HandPose.Joint, Double)] = [
            (.indexBase, .indexMiddle, .indexTip, -0.06), (.middleBase, .middleMiddle, .middleTip, -0.01),
            (.ringBase, .ringMiddle, .ringTip, 0.04), (.littleBase, .littleMiddle, .littleTip, 0.09)]
        for (i, f) in fingers.enumerated() {
            p[f.0] = HandPoint(x + f.3, y + 0.2)
            p[f.1] = HandPoint(x + f.3 * 1.2, y + 0.3)
            let straight = shape == .ok ? i > 0 : up?.contains(i) ?? (shape == .open || (shape == .two && i < 2))
            p[f.2] = HandPoint(x + f.3 * (straight ? 1.6 : 1), y + (straight ? 0.42 : 0.18))
        }
        if shape == .ok { // 👌
            p[.indexTip] = HandPoint(x - 0.1, y + 0.26)
            p[.thumbTip] = HandPoint(x - 0.12, y + 0.26)
        }
        return HandPose(points: p)
    }
    private func play(_ r: inout AirDeckRecognizer, _ pose: HandPose?, _ seconds: Double, _ t: inout Double) -> [AirDeckRecognizer.Event] {
        var events: [AirDeckRecognizer.Event] = []
        for _ in 0..<Int(seconds * 15) { t += 1.0 / 15; events += r.feed(pose, now: t) }
        return events
    }

    /// Finger positions Apple's hand model reported for a real "scissors" photo.
    func testRealScissorsPhotoIsTwoFingers() {
        let p: [HandPose.Joint: HandPoint] = [
            .wrist: HandPoint(0.438, 0.062), .indexBase: HandPoint(0.512, 0.445), .indexMiddle: HandPoint(0.537, 0.622), .indexTip: HandPoint(0.554, 0.779),
            .middleBase: HandPoint(0.391, 0.424), .middleMiddle: HandPoint(0.352, 0.615), .middleTip: HandPoint(0.305, 0.782),
            .ringBase: HandPoint(0.292, 0.373), .ringMiddle: HandPoint(0.295, 0.482), .ringTip: HandPoint(0.358, 0.398),
            .littleBase: HandPoint(0.225, 0.333), .littleMiddle: HandPoint(0.253, 0.423), .littleTip: HandPoint(0.319, 0.356)]
        XCTAssertEqual(HandPose(points: p).shape, .two)
    }

    private func rows(_ events: [AirDeckRecognizer.Event]) -> Int {
        events.reduce(0) { if case .listMoved(let n) = $1 { return $0 + n }; return $0 }
    }
    func testOpenHandDoesNotScroll() {
        var r = AirDeckRecognizer(), t = 0.0
        XCTAssertEqual(play(&r, hand(.ok), 0.8, &t), [.listOpened])
        for y in [0.5, 0.8, 0.2] { XCTAssertTrue(play(&r, hand(.open, y: y), 1, &t).isEmpty) }
        XCTAssertEqual(play(&r, hand(.fist), 1, &t), [.listSelected])
        XCTAssertTrue(play(&r, hand(.open), 1, &t).isEmpty)
    }

    /// Fingers side by side. tilt 0: upright, 1: fingertips dropped to the knuckles, as seen by the camera.
    private func joined(x: Double = 0.6, y: Double = 0.5, tilt: Double = 0) -> HandPose {
        var p = hand(.open, x: x, y: y).points
        let tips: [(HandPose.Joint, HandPose.Joint, Double)] = [(.indexTip, .indexMiddle, -0.05), (.middleTip, .middleMiddle, -0.01), (.ringTip, .ringMiddle, 0.03), (.littleTip, .littleMiddle, 0.07)]
        for (tip, middle, dx) in tips {
            p[tip] = HandPoint(x + dx, y + 0.42 - 0.26 * tilt)
            p[middle] = HandPoint(x + dx, y + 0.3 - 0.08 * tilt)
        }
        return HandPose(points: p)
    }
    private func glide(_ r: inout AirDeckRecognizer, _ from: Double, _ to: Double, _ seconds: Double, _ t: inout Double, _ pose: (Double) -> HandPose) -> [AirDeckRecognizer.Event] {
        let n = Int(seconds * 15)
        return (1...n).flatMap { i -> [AirDeckRecognizer.Event] in
            t += 1.0 / 15
            return r.feed(pose(from + (to - from) * Double(i) / Double(n)), now: t)
        }
    }

    private var one: HandPose { hand(.other, up: [0]) }

    func testOneFingerGoesUpTwoFingersGoDown() {
        var r = AirDeckRecognizer(), t = 0.0
        XCTAssertTrue(play(&r, hand(.two), 2, &t).isEmpty, "✌️ no longer opens the list")
        XCTAssertEqual(play(&r, hand(.ok), 2, &t), [.listOpened])
        XCTAssertEqual(play(&r, hand(.two), 0.5, &t), [.listMoved(1)], "a short look is one row")
        XCTAssertTrue(play(&r, hand(.open), 0.4, &t).isEmpty)
        XCTAssertEqual(play(&r, one, 0.5, &t), [.listMoved(-1)])
        let run = play(&r, hand(.two), 5, &t)
        XCTAssertTrue((9...14).contains(rows(run)), "holding runs, at a pace that can be read: \(rows(run))")
        XCTAssertTrue(run.allSatisfy { $0 == .listMoved(1) })
        XCTAssertEqual(play(&r, hand(.fist), 0.5, &t), [.listSelected])
    }

    func testOneFingerRightAfterOpeningAndPointingAtTheFloor() {
        var r = AirDeckRecognizer(), t = 0.0
        _ = play(&r, hand(.ok), 0.8, &t)
        XCTAssertEqual(play(&r, one, 0.5, &t), [.listMoved(-1)])
        let floor = HandPose(points: one.points.mapValues { HandPoint($0.x, 1 - $0.y) })
        XCTAssertEqual(play(&r, floor, 0.5, &t), [.listMoved(1)])
    }

    func testChangingShapeAndBadPicturesDoNotAddRows() {
        var r = AirDeckRecognizer(), t = 0.0
        _ = play(&r, hand(.ok), 0.8, &t)
        _ = play(&r, hand(.open), 0.5, &t)
        // Closing the hand passes through two and one finger for a moment.
        XCTAssertEqual(play(&r, hand(.two), 0.14, &t) + play(&r, one, 0.14, &t) + play(&r, hand(.fist), 0.5, &t), [.listSelected])
        _ = play(&r, hand(.open), 0.5, &t)
        XCTAssertEqual(play(&r, hand(.two), 0.3, &t) + play(&r, hand(.other, up: [0, 2]), 0.07, &t) + play(&r, hand(.two), 0.2, &t), [.listMoved(1)])
    }

    func testOkSignOpensTheListNotTheRingAndSurvivesABadPicture() {
        var r = AirDeckRecognizer(), t = 0.0
        XCTAssertTrue(play(&r, hand(.ok), 0.3, &t).isEmpty, "a passing sign does nothing")
        XCTAssertTrue(play(&r, hand(.fist), 0.5, &t).isEmpty)
        XCTAssertEqual(play(&r, hand(.ok), 0.34, &t) + play(&r, hand(.open), 0.07, &t) + play(&r, hand(.ok), 0.34, &t), [.listOpened])
        XCTAssertTrue(r.isListing)
    }

    func testOkSignAgainGoesBackOncePerSign() {
        var r = AirDeckRecognizer(), t = 0.0
        XCTAssertEqual(play(&r, hand(.ok), 2, &t), [.listOpened], "the sign that opened it does not go back")
        XCTAssertTrue(play(&r, hand(.open), 0.5, &t).isEmpty)
        XCTAssertEqual(play(&r, hand(.ok), 2, &t), [.listBack])
        // The app closes the list on the first page; the same sign must not open it again.
        r.endList()
        XCTAssertTrue(play(&r, hand(.ok), 1.5, &t).isEmpty)
        XCTAssertTrue(play(&r, hand(.fist), 0.6, &t).isEmpty)
        XCTAssertEqual(play(&r, hand(.ok), 0.8, &t), [.listOpened])
    }

    func testAShortSweepToTheLeftIsEnough() {
        var r = AirDeckRecognizer(), t = 0.0
        _ = play(&r, hand(.ok), 0.8, &t)
        _ = play(&r, hand(.open), 0.5, &t)
        XCTAssertEqual(glide(&r, 0.6, 0.35, 0.3, &t) { self.hand(.open, x: $0) }, [.listBack])
    }

    func testFlickeringFistChoosesOnce() {
        var r = AirDeckRecognizer(), t = 0.0
        _ = play(&r, hand(.ok), 0.8, &t)
        _ = play(&r, hand(.open), 0.5, &t)
        var events = play(&r, hand(.fist), 0.4, &t)
        for bad in [one, hand(.open), hand(.two)] { events += play(&r, bad, 0.07, &t) + play(&r, hand(.fist), 0.4, &t) }
        XCTAssertEqual(events, [.listSelected])
    }

    func testPaceSetting() {
        func run(_ pace: Double) -> Int {
            var r = AirDeckRecognizer(), t = 0.0
            r.pace = pace
            _ = play(&r, hand(.ok), 0.8, &t)
            return rows(play(&r, hand(.two), 5, &t))
        }
        XCTAssertLessThan(run(1.5), run(1))
        XCTAssertLessThan(run(1), run(0.55))
    }

    func testClosingTheHandDoesNotCarryTheListOn() {
        var l = DeckList(title: "x", rows: ["a", "b", "c", "d"])
        l.move(1, at: 1)
        l.move(1, at: 2)
        l.move(1, at: 2.3)
        l.rewind(to: 2.1)
        XCTAssertEqual(l.index, 2)
        l.move(5, at: 3)
        l.move(1, at: 4) // already at the end: nothing to undo
        l.rewind(to: 3.9)
        XCTAssertEqual(l.index, 3)
    }

    func testRealFistAndScissorsDirections() {
        XCTAssertNil(hand(.fist).listDirection)
        XCTAssertNil(hand(.open).listDirection)
        XCTAssertNil(hand(.ok).listDirection)
        XCTAssertEqual(hand(.ok).shape, .ok)
        XCTAssertEqual(hand(.open).shape, .open)
        XCTAssertEqual(hand(.two).listDirection, 1)
        XCTAssertEqual(one.listDirection, -1)
    }

    func testSweepsInTheListGoBackAndChoose() {
        for flat in [true, false] {
            var r = AirDeckRecognizer(), t = 0.0
            let pose = { (x: Double) in flat ? self.joined(x: x) : self.hand(.open, x: x) }
            _ = play(&r, hand(.ok), 0.8, &t)
            _ = play(&r, pose(0.6), 0.5, &t)
            XCTAssertEqual(glide(&r, 0.6, 0.1, 0.4, &t, pose), [.listBack])
            XCTAssertEqual(glide(&r, 0.1, 0.6, 0.4, &t, pose), [], "the way back is not a sweep")
            XCTAssertEqual(play(&r, pose(0.6), 0.8, &t), [])
            XCTAssertEqual(glide(&r, 0.6, 1.1, 0.4, &t, pose), [.listSelected])
            XCTAssertEqual(play(&r, nil, 2.5, &t), [.listClosed])
            XCTAssertFalse(r.isListing)
        }
    }

    func testRingSlotOpensTheListWithoutChoosingARow() {
        var r = AirDeckRecognizer(), t = 0.0
        _ = play(&r, hand(.open), 1, &t)
        _ = play(&r, hand(.fist), 0.3, &t)
        XCTAssertEqual(r.openList(now: t), [.listOpened])
        XCTAssertTrue(play(&r, hand(.fist), 1, &t).isEmpty)
    }

    func testListWindowKeepsTheMarkedRowVisible() {
        var l = DeckList(title: "x", rows: (0..<30).map(String.init))
        XCTAssertEqual(l.window, 0..<7)
        l.move(10)
        XCTAssertEqual(l.window, 7..<14)
        l.move(100)
        XCTAssertEqual(l.index, 29)
        XCTAssertEqual(l.window, 23..<30)
        l.move(-100)
        XCTAssertEqual(l.index, 0)
        var empty = DeckList(title: "x", rows: [])
        empty.move(1)
        XCTAssertEqual(empty.window, 0..<0)
    }
}
