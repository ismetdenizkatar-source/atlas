import XCTest
@testable import AtlasCore

final class M99EchoAlignerTests: XCTestCase {
    /// Noise shaped into syllables, so it has loud and quiet moments like speech.
    private func voice(_ n: Int, _ seed: UInt64, _ amp: Float) -> [Float] {
        var s = seed, low: Float = 0
        return (0..<n).map { i in
            s = s &* 6364136223846793005 &+ 1442695040888963407
            low += ((Float(s >> 40) / Float(1 << 24) - 0.5) * 2 - low) * 0.4
            return low * amp * Float(0.55 + 0.45 * sin(Double(i) / 16_000 * 25))
        }
    }

    /// The Mac plays `delay` seconds later than it says. Returns decibels removed in the last second and the measured shift.
    private func run(delay: Double, aligned: Bool, user: Float = 0) -> (removed: Double, shift: Double?) {
        let own = voice(16_000 * 8, 1, 0.3), talk = voice(16_000 * 8, 7, user), late = Int(delay * 16_000)
        let canceller = EchoCanceller(), aligner = EchoAligner()
        func reference(_ time: Double, _ count: Int) -> [Float] {
            let first = Int((time * 16_000).rounded())
            return (0..<count).map { own.indices.contains(first + $0) ? own[first + $0] : 0 }
        }
        var before = 0.0, after = 0.0
        for start in stride(from: 0, to: 16_000 * 7, by: 480) {
            let time = Double(start) / 16_000
            let echo = (start..<(start + 480)).map { i -> Float in
                let k = i - late
                return (own.indices.contains(k) ? own[k] * 0.35 : 0) + (own.indices.contains(k - 200) ? own[k - 200] * 0.12 : 0)
            }
            let mic = echo.indices.map { echo[$0] + talk[start + $0] }
            let out = canceller.process(mic, reference: reference(time + (aligned ? aligner.shift ?? 0 : 0), 480))
            aligner.push(mic, at: time) { reference($0, $1) }
            if start > 16_000 * 6 {
                for i in echo.indices { before += Double(echo[i] * echo[i]); after += Double((out[i] - talk[start + i]) * (out[i] - talk[start + i])) }
            }
        }
        return (10 * log10(before / max(after, 1e-12)), aligner.shift)
    }

    func testAnUnreportedDelayIsMeasuredAndTheEchoIsRemoved() throws {
        // What the user's Mac showed: nothing is removed when the clocks are too far apart.
        XCTAssertLessThan(run(delay: 0.25, aligned: false).removed, 1)
        for delay in [0.02, 0.12, 0.25, 0.45] {
            let result = run(delay: delay, aligned: true)
            XCTAssertEqual(try XCTUnwrap(result.shift), -delay + EchoAligner.lead, accuracy: 0.002)
            XCTAssertGreaterThan(result.removed, 10, "\(delay)")
        }
    }

    func testPlaybackThatRunsAheadIsFoundToo() throws {
        XCTAssertEqual(try XCTUnwrap(run(delay: -0.1, aligned: true).shift), 0.1 + EchoAligner.lead, accuracy: 0.002)
    }

    func testTheUserTalkingDoesNotLeadItAstray() throws {
        XCTAssertEqual(try XCTUnwrap(run(delay: 0.25, aligned: true, user: 0.08).shift), -0.25 + EchoAligner.lead, accuracy: 0.002)
    }

    func testUnrelatedSoundIsNotAMatch() {
        let aligner = EchoAligner(), mic = voice(16_000 * 4, 3, 0.2), own = voice(16_000 * 8, 5, 0.2)
        for start in stride(from: 0, to: mic.count, by: 1_600) {
            aligner.push(Array(mic[start..<(start + 1_600)]), at: Double(start) / 16_000) { time, count in
                let first = Int(time * 16_000) + 16_000
                return (0..<count).map { own.indices.contains(first + $0) ? own[first + $0] : 0 }
            }
        }
        XCTAssertNil(aligner.shift)
    }
}
