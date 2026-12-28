import Foundation

/// One step of a routine. Only harmless things ATLAS may do without asking; nothing here can close, delete, send or type.
public enum RoutineStep: Equatable {
    case open(String), playlist(String), song(String), volume(Int), timer(Int), pause, radio(String), say(String)

    static func parse(_ text: String) -> RoutineStep? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        guard let verb = parts.first.map(WakeWord.fold) else { return nil }
        let value = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        func number(_ range: ClosedRange<Int>) -> Int? {
            Int(value.filter(\.isNumber)).flatMap { range.contains($0) ? $0 : nil }
        }
        switch verb {
        case "aç": return value.isEmpty ? nil : .open(value)
        case "playlist", "liste": return value.isEmpty ? nil : .playlist(value)
        case "şarkı", "çal": return value.isEmpty ? nil : .song(value)
        case "ses": return number(0...100).map(RoutineStep.volume)
        case "zamanlayıcı", "süre": return number(1...240).map(RoutineStep.timer)
        case "duraklat": return .pause
        case "radyo": return value.isEmpty ? nil : .radio(value)
        case "söyle": return value.isEmpty ? nil : .say(String(value.prefix(200)))
        default: return nil
        }
    }

    var line: String {
        switch self {
        case .open(let name): return "aç " + name
        case .playlist(let name): return "playlist " + name
        case .song(let name): return "şarkı " + name
        case .volume(let level): return "ses \(level)"
        case .timer(let minutes): return "zamanlayıcı \(minutes)"
        case .pause: return "duraklat"
        case .radio(let name): return "radyo " + name
        case .say(let text): return "söyle " + text
        }
    }

    /// The existing tool that does this step; nil for `say`, which is part of the answer.
    public var tool: (name: String, input: JSONValue)? {
        switch self {
        case .open(let name): return ("uygulama_ac", ["ad": .string(name)])
        case .playlist(let name): return ("muzik", ["islem": "cal", "playlist": .string(name)])
        case .song(let name): return ("muzik", ["islem": "cal", "sorgu": .string(name)])
        case .volume(let level): return ("ses_duzeyi", ["yuzde": .number(Double(level))])
        case .timer(let minutes): return ("zamanlayici_kur", ["dakika": .number(Double(minutes))])
        case .pause: return ("muzik", ["islem": "duraklat"])
        case .radio(let name): return ("radyo", ["islem": "cal", "ad": .string(name)])
        case .say: return nil
        }
    }
}

public struct Routine: Equatable {
    public let name: String
    public let steps: [RoutineStep]
    public init(name: String, steps: [RoutineStep]) { self.name = name; self.steps = steps }

    /// "Çalışma modu: playlist Gece Sürüşü; ses 30; aç Unity"
    public static func parse(_ line: String) -> Routine? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let name = SpeechText.collapse(String(line[..<colon]))
        let raw = line[line.index(after: colon)...].split(separator: ";").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let steps = raw.compactMap(RoutineStep.parse)
        guard (2...40).contains(name.count), !steps.isEmpty, steps.count == raw.count, steps.count <= 10 else { return nil }
        return Routine(name: name, steps: steps)
    }

    public var line: String { name + ": " + steps.map(\.line).joined(separator: "; ") }
}

public final class RoutineStore {
    public static let limit = 30
    public static let example = "Çalışma modu: ses 30; aç Notlar; zamanlayıcı 50; söyle Kolay gelsin"
    private let url: URL
    public private(set) var routines: [Routine]

    public init(url: URL) {
        self.url = url
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        routines = text.split(separator: "\n").compactMap { Routine.parse(String($0)) }
    }

    public var text: String { routines.map(\.line).joined(separator: "\n") }

    /// Saves the edited text and returns the lines that could not be understood; those are not saved.
    public func replace(with text: String) -> [String] {
        var bad: [String] = [], kept: [Routine] = []
        for line in text.split(separator: "\n").map(String.init) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            if let routine = Routine.parse(line), kept.count < Self.limit { kept.append(routine) } else { bad.append(line) }
        }
        routines = kept
        save()
        return bad
    }

    public func put(_ routine: Routine) -> Bool {
        routines.removeAll { WakeWord.fold($0.name) == WakeWord.fold(routine.name) }
        guard routines.count < Self.limit else { return false }
        routines.append(routine)
        save()
        return true
    }

    public func named(_ name: String) -> Routine? {
        let key = WakeWord.fold(name)
        return routines.first { WakeWord.fold($0.name) == key }
            ?? routines.first { WakeWord.fold($0.name) == key + " modu" || WakeWord.fold($0.name) + " modu" == key }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: .atomic)
    }
}
