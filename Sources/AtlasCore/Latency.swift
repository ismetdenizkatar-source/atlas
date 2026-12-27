import Foundation

/// Measured delays, kept in a bounded window so long sessions do not grow memory.
public struct LatencyStats {
    public struct Summary: Equatable { public let count: Int; public let mean: Double; public let p95: Double }
    public static let capacity = 200
    /// Targets in milliseconds; a name without samples is reported as not measured.
    public static let targets: [(name: String, label: String, ms: Double)] = [
        ("uyandırma", "uyandırma", 500), ("kesme", "kesme (susma)", 400), ("kesme sonrası", "kesme sonrası anlama", 1_500),
        ("yerel komut", "yerel komut", 1_000), ("ilk sesli yanıt", "ilk sesli yanıt", 2_000),
    ]
    private var samples: [String: [Double]] = [:]
    public init() {}

    public mutating func record(_ name: String, ms: Double) {
        var list = samples[name, default: []]
        list.append(ms)
        if list.count > Self.capacity { list.removeFirst(list.count - Self.capacity) }
        samples[name] = list
    }

    public func summary(_ name: String) -> Summary? {
        guard let list = samples[name], !list.isEmpty else { return nil }
        let sorted = list.sorted()
        let rank = max(1, Int((0.95 * Double(sorted.count)).rounded(.up)))
        return Summary(count: list.count, mean: list.reduce(0, +) / Double(list.count), p95: sorted[rank - 1])
    }

    public func report() -> String {
        Self.targets.map { target in
            guard let s = summary(target.name) else { return "\(target.label): ölçülmedi" }
            let verdict = s.p95 <= target.ms ? "hedef içinde" : "hedef dışında"
            return "\(target.label): ort. \(Int(s.mean)) ms, p95 \(Int(s.p95)) ms, \(s.count) ölçüm, \(verdict) (\(Int(target.ms)) ms)"
        }.joined(separator: "\n")
    }
}
