import Foundation

/// Finds how far the clock of what ATLAS plays is from the clock of the microphone, by comparing the sounds themselves.
/// Macs start and buffer audio with delays nobody reports, and the echo canceller is useless when it looks at the wrong moment.
public final class EchoAligner {
    /// Add this to a microphone time to get the matching playback time. nil until it has been measured.
    public private(set) var shift: TimeInterval?
    /// The canceller gets the sound this much before its echo, so small errors never put the echo first.
    static let lead = 0.015
    private static let window = 16_000, rate = 4_000.0, early = 0.6, late = 0.25
    private var microphone: [Float] = []
    private var start = 0.0
    private var candidate: TimeInterval?

    public init() {}

    /// `reference(time, count)` is what ATLAS played from that moment on.
    public func push(_ samples: [Float], at time: TimeInterval, reference: (TimeInterval, Int) -> [Float]?) {
        let expected = start + Double(microphone.count) / 16_000
        if microphone.isEmpty || abs(time - expected) > 0.03 { microphone.removeAll(keepingCapacity: true); start = time }
        microphone.append(contentsOf: samples)
        guard microphone.count >= Self.window else { return }
        defer { microphone.removeAll(keepingCapacity: true) }
        let wanted = Self.window + Int((Self.early + Self.late) * 16_000)
        guard let played = reference(start - Self.early, wanted), played.count == wanted,
              let found = Self.lag(Array(microphone.prefix(Self.window)), in: played) else { return }
        let measured = found.seconds - Self.early
        // One very clear match, or two that agree. A small wobble is left to the canceller.
        guard found.strength > 0.55 || candidate.map({ abs($0 - measured) < 0.003 }) == true else { candidate = measured; return }
        candidate = measured
        if let shift, abs(shift + Self.lead - measured) < 0.002 { return }
        shift = measured - Self.lead
    }

    public func reset() { microphone = []; candidate = nil; shift = nil }

    /// Where `short` fits best inside `long`, both at 16 kHz.
    static func lag(_ short: [Float], in long: [Float]) -> (seconds: Double, strength: Double)? {
        /// A quarter of the rate, with the bass that every voice shares taken down.
        func reduce(_ x: [Float]) -> [Float] {
            var last: Float = 0
            return stride(from: 0, to: x.count - 3, by: 4).map { i in
                let mean = (x[i] + x[i + 1] + x[i + 2] + x[i + 3]) / 4
                defer { last = mean }
                return mean.isFinite ? mean - 0.9 * last : 0
            }
        }
        let a = reduce(short), b = reduce(long)
        let count = a.count, lags = b.count - a.count
        guard count > 0, lags > 0 else { return nil }
        let energy = a.reduce(0) { $0 + $1 * $1 }
        guard energy > 1e-7 else { return nil }
        var running = b[0..<count].reduce(0) { $0 + $1 * $1 }
        var best = (lag: 0, value: Float(0))
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                for lag in 0..<lags {
                    var sum = SIMD8<Float>.zero
                    let x = UnsafeRawPointer(a.baseAddress!), y = UnsafeRawPointer(b.baseAddress! + lag)
                    for k in 0..<(count / 8) {
                        sum += x.loadUnaligned(fromByteOffset: k * 32, as: SIMD8<Float>.self) * y.loadUnaligned(fromByteOffset: k * 32, as: SIMD8<Float>.self)
                    }
                    if running > 1e-5 {
                        let value = abs(sum.sum()) / (energy * running).squareRoot()
                        if value > best.value { best = (lag, value) }
                    }
                    running = max(0, running + b[lag + count] * b[lag + count] - b[lag] * b[lag])
                }
            }
        }
        guard best.value > 0.2 else { return nil }
        return (Double(best.lag) / rate, Double(best.value))
    }
}
