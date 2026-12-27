import Foundation

/// Removes ATLAS's own voice from the microphone. ATLAS knows exactly what it is playing; an adaptive filter learns
/// how the speaker and the room change it and subtracts that, so the user can be heard even when ATLAS is louder.
public final class EchoCanceller {
    static let taps = 2048 // 128 ms at 16 kHz
    private let weights = UnsafeMutablePointer<Float>.allocate(capacity: taps)
    private let history = UnsafeMutablePointer<Float>.allocate(capacity: taps * 2)
    private var position = 0
    private var power: Float = 0
    private var errorLevel: Float = 0
    private var micLevel: Float = 0
    private var adapted = 0
    /// The filter has explained most of the sound at least once. Before that, a poor result means "not learned yet", not "somebody is talking".
    private var learned = false
    private var frozen = 0
    private var worse = 0
    private var before = 0.0
    private var after = 0.0

    public init() { reset() }
    deinit { weights.deallocate(); history.deallocate() }

    public func reset() {
        weights.initialize(repeating: 0, count: Self.taps)
        history.initialize(repeating: 0, count: Self.taps * 2)
        position = 0
        power = 0
        errorLevel = 0
        micLevel = 0
        adapted = 0
        learned = false
        frozen = 0
        worse = 0
    }

    /// How much quieter ATLAS's voice became, in decibels; nil before there is enough to judge.
    public var reduction: Double? { before > 0 && after > 0 && adapted > 32_000 ? 10 * log10(before / after) : nil }

    /// `reference` is what ATLAS plays, as long as `microphone`. Returns the microphone without ATLAS's voice.
    public func process(_ raw: [Float], reference: [Float]) -> [Float] {
        guard raw.count == reference.count, !raw.isEmpty else { return raw }
        let microphone = raw.map { $0.isFinite ? $0 : 0 }
        typealias Wide = SIMD8<Float>
        let taps = Self.taps, stride = MemoryLayout<Wide>.stride
        let w = UnsafeMutableRawPointer(weights)
        var out = microphone
        var errorSum: Float = 0, micSum: Float = 0
        for i in microphone.indices {
            if position == 0 {
                (history + taps).update(from: history, count: taps)
                position = taps
            }
            position -= 1
            let oldest = history[position + taps], newest = reference[i].isFinite ? reference[i] : 0
            history[position] = newest
            power = max(0, power + newest * newest - oldest * oldest)
            let x = UnsafeRawPointer(history + position)
            var sum = Wide.zero
            for k in 0..<(taps / 8) {
                sum += w.loadUnaligned(fromByteOffset: k * stride, as: Wide.self) * x.loadUnaligned(fromByteOffset: k * stride, as: Wide.self)
            }
            let mic = microphone[i]
            let error = mic - sum.sum()
            out[i] = error
            errorSum += error * error
            micSum += mic * mic
            guard power > 0.05 else { continue }
            // Somebody else is talking when the filter suddenly explains little: hold what was learned.
            var rate: Float = 0.4
            if learned, errorLevel > 0.35 * micLevel {
                rate *= 0.04
                frozen += 1
                // Nobody talks over ATLAS this long: the room changed, so learn again.
                if frozen > 48_000 { learned = false; frozen = 0 }
            } else if frozen > 0 { frozen -= 1 }
            let step = Wide(repeating: rate * error / (power + 0.05))
            for k in 0..<(taps / 8) {
                let offset = k * stride
                w.storeBytes(of: w.loadUnaligned(fromByteOffset: offset, as: Wide.self) + step * x.loadUnaligned(fromByteOffset: offset, as: Wide.self),
                             toByteOffset: offset, as: Wide.self)
            }
            adapted += 1
        }
        let count = Float(microphone.count), blend = min(1, 0.25 * count / 320)
        errorLevel += (errorSum / count - errorLevel) * blend
        micLevel += (micSum / count - micLevel) * blend
        if power > 0.05, errorLevel < 0.2 * micLevel { learned = true }
        guard errorSum.isFinite else { reset(); return microphone }
        if power > 0.05 {
            before += (Double(micSum) - before) * 0.01
            after += (Double(min(errorSum, micSum)) - after) * 0.01
        }
        // The room or the volume changed so much that the filter makes things worse: start again.
        if errorSum > micSum * 1.3, power > 0.05 {
            worse += 1
            if worse > Int(12 * 320 / max(1, count)) { reset() }
            return microphone
        }
        worse = max(0, worse - 1)
        return errorSum > micSum ? microphone : out
    }
}

extension PlaybackReference {
    /// What the speaker plays from `position` on; silence outside the recording.
    public func block(at position: TimeInterval, count: Int, gain: Float) -> [Float] {
        guard position.isFinite, abs(position) < 10_000 else { return [Float](repeating: 0, count: count) }
        let first = Int((position * 16_000).rounded())
        return (0..<count).map { i in full.indices.contains(first + i) ? full[first + i] * gain : 0 }
    }
}

/// Counts for the health report: where talking over ATLAS gets stuck. No words are kept.
public struct BargeInStats: Equatable {
    public var lowered = 0, echo = 0, checked = 0, accepted = 0, unclear = 0, paused = 0, resumed = 0
    public init() {}
    public func report(reduction: Double?) -> String {
        guard lowered + checked > 0 else { return "ses üstüne konuşma algılanmadı" + (reduction.map { ", yankı azaltma \(Int($0)) dB" } ?? "") }
        return "kısma \(lowered), yankı çıktı \(echo), denetlenen \(checked), kabul \(accepted), anlaşılmayan \(unclear), hemen susma \(paused), devam etme \(resumed)"
            + (reduction.map { ", yankı azaltma \(Int($0)) dB" } ?? ", yankı azaltma ölçülmedi")
    }
}
