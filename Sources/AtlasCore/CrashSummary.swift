import Foundation

/// A short, readable reason from a macOS crash report (.ips) of ATLAS: error type, message and where it happened.
/// Crash reports hold function names, not conversations; home folder paths are masked anyway.
public enum CrashSummary {
    public static func parse(_ report: String) -> String? {
        guard let split = report.firstIndex(of: "\n") else { return nil }
        func decode(_ part: Substring) -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: Data(part.utf8)) }
        guard let header = decode(report[..<split]), let body = decode(report[report.index(after: split)...]),
              let images = body["usedImages"]?.arrayValue else { return nil }

        var lines = ["sürüm " + (header["app_version"]?.stringValue ?? "?")]
        let exception = body["exception"]
        lines[0] += ", " + [exception?["type"]?.stringValue, exception?["signal"]?.stringValue, body["termination"]?["indicator"]?.stringValue]
            .compactMap { $0 }.joined(separator: " / ")
        if case .object(let notes)? = body["asi"] {
            for text in notes.values.compactMap(\.arrayValue).joined().compactMap(\.stringValue).prefix(2) {
                lines.append("neden: " + String(text.prefix(300)))
            }
        }
        func number(_ value: JSONValue?) -> Int? { value?.doubleValue.map { Int($0) } }
        var frames = body["lastExceptionBacktrace"]?.arrayValue ?? []
        if frames.isEmpty, let threads = body["threads"]?.arrayValue {
            let index = number(body["faultingThread"]) ?? 0
            if threads.indices.contains(index) { frames = threads[index]["frames"]?.arrayValue ?? [] }
        }
        // The first calls show what failed; ATLAS's own calls show from where.
        var picked: [String] = []
        var own = 0
        for (i, frame) in frames.enumerated() {
            let image = number(frame["imageIndex"]).flatMap { images.indices.contains($0) ? images[$0]["name"]?.stringValue : nil } ?? "?"
            guard i < 5 || (image == "ATLAS" && own < 5) else { continue }
            if image == "ATLAS" { own += 1 }
            picked.append("  " + [image, frame["symbol"]?.stringValue.map { String($0.prefix(90)) }, "+\(number(frame["imageOffset"]) ?? 0)"]
                .compactMap { $0 }.joined(separator: " "))
        }
        lines += picked
        return lines.joined(separator: "\n").replacingOccurrences(of: #"/Users/[^/\s]+"#, with: "~", options: .regularExpression)
    }
}
