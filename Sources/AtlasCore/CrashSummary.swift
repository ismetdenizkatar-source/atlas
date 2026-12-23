import Foundation

/// A short, readable reason from a macOS crash report (.ips) of ATLAS: error type, message and where it happened.
/// Crash reports hold function names, not conversations; home folder paths are masked anyway.
public enum CrashSummary {
    private struct Frame { let image: String; let symbol: String?; let offset: Int }

    private static func number(_ value: JSONValue?) -> Int? { value?.doubleValue.map { Int($0) } }

    private static func read(_ report: String) -> (header: JSONValue, body: JSONValue, frames: [Frame])? {
        guard let split = report.firstIndex(of: "\n") else { return nil }
        func decode(_ part: Substring) -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: Data(part.utf8)) }
        guard let header = decode(report[..<split]), let body = decode(report[report.index(after: split)...]),
              let images = body["usedImages"]?.arrayValue else { return nil }
        var frames = body["lastExceptionBacktrace"]?.arrayValue ?? []
        if frames.isEmpty, let threads = body["threads"]?.arrayValue {
            let index = number(body["faultingThread"]) ?? 0
            if threads.indices.contains(index) { frames = threads[index]["frames"]?.arrayValue ?? [] }
        }
        return (header, body, frames.map { frame in
            let image = number(frame["imageIndex"]).flatMap { images.indices.contains($0) ? images[$0]["name"]?.stringValue : nil } ?? "?"
            return Frame(image: image, symbol: frame["symbol"]?.stringValue.map { String($0.prefix(90)) }, offset: number(frame["imageOffset"]) ?? 0)
        })
    }

    public static func parse(_ report: String) -> String? {
        guard let (header, body, frames) = read(report) else { return nil }
        let exception = body["exception"]
        let version: String = header["app_version"]?.stringValue ?? "?"
        let kinds: [String?] = [exception?["type"]?.stringValue, exception?["signal"]?.stringValue, body["termination"]?["indicator"]?.stringValue]
        var lines: [String] = ["sürüm \(version), " + kinds.compactMap { $0 }.joined(separator: " / ")]
        if case .object(let notes)? = body["asi"] {
            for text in notes.values.compactMap(\.arrayValue).joined().compactMap(\.stringValue).prefix(2) {
                lines.append("neden: " + String(text.prefix(300)))
            }
        }
        // The first calls show what failed; ATLAS's own calls, and the one right before them, show from where.
        let first = frames.firstIndex { $0.image == "ATLAS" }
        var own = 0
        for (i, frame) in frames.enumerated() {
            let ours = frame.image == "ATLAS"
            guard i < 5 || (ours && own < 5) || (first.map { i >= $0 - 2 && i < $0 } ?? false) else { continue }
            if ours { own += 1 }
            lines.append("  " + [frame.image, frame.symbol, "+\(frame.offset)"].compactMap { $0 }.joined(separator: " "))
        }
        return mask(lines.joined(separator: "\n"))
    }

    /// Version and the first ATLAS function, for older crashes.
    public static func line(_ report: String) -> String? {
        guard let (header, _, frames) = read(report) else { return nil }
        let version: String = header["app_version"]?.stringValue ?? "?"
        var place = "ATLAS dışında"
        if let ours = frames.first(where: { $0.image == "ATLAS" }) { place = ours.symbol ?? "ATLAS +\(ours.offset)" }
        return mask("sürüm \(version) · \(place)")
    }

    private static func mask(_ text: String) -> String {
        text.replacingOccurrences(of: #"/Users/[^/\s]+"#, with: "~", options: .regularExpression)
    }
}
