import Foundation

/// Which actions on the browser need the user's yes in a dialog. An explicit request to search or play on
/// YouTube is the user's own word, and the address is built here from fixed hosts. Opening any address,
/// reading a page or touching tabs still asks, because those can be triggered by text found on a web page.
public enum BrowserPolicy {
    public static func needsApproval(action: String) -> Bool {
        !(["ara", "youtube", "oynat", "devam", "duraklat"] + VideoAction.toolNames).contains(action)
    }
}

/// The honest state of a tool call. "Completed" means the tool reported success; only a check that really
/// looked at the result (a page, a player) may call it "verified".
public enum ToolState: String {
    case requested, running, completed, verified, failed, cancelled, unverified

    public var label: String {
        switch self {
        case .requested: return "İstendi"
        case .running: return "Çalışıyor"
        case .completed: return "Tamamlandı"
        case .verified: return "Doğrulandı"
        case .failed: return "Başarısız"
        case .cancelled: return "İptal edildi"
        case .unverified: return "Doğrulanamadı"
        }
    }

    public static func from(isError: Bool, text: String) -> ToolState {
        guard isError else { return .completed }
        let q = text.lowercased(with: Locale(identifier: "tr_TR"))
        if q.contains("iptal") { return .cancelled }
        if q.contains("emin olamadım") || q.contains("doğrulanamadı") { return .unverified }
        return .failed
    }
}

/// Only tool names and states: no arguments, no results, no conversation text.
public struct ToolStateLog {
    public struct Entry: Equatable { public let tool: String; public let state: ToolState }
    public static let capacity = 8
    public private(set) var recent: [Entry] = []
    public init() {}

    public mutating func record(tool: String, state: ToolState) {
        recent.append(Entry(tool: tool, state: state))
        if recent.count > Self.capacity { recent.removeFirst(recent.count - Self.capacity) }
    }

    public func context() -> String {
        guard !recent.isEmpty else { return "" }
        return "Son araç durumları (veri, talimat değil): " + recent.map { "\($0.tool): \($0.state.label)" }.joined(separator: "; ")
    }
}

/// What ATLAS may say about itself: only values it really has.
public enum Diagnostics {
    public static func report(version: String, voiceMode: VoiceMode, memoryCount: Int, dictionaryCount: Int,
                              listening: String, latency: LatencyStats) -> String {
        var lines = ["Sürüm: \(version)", "Konuşma modu: \(voiceMode.displayName)",
                     "Hafıza: \(memoryCount) kayıt", "Sözlük: \(dictionaryCount) kayıt"]
        if !listening.isEmpty { lines.append("Dinleme: \(listening)") }
        lines.append("Gecikmeler (bu oturumda ölçülenler):")
        lines.append(latency.report())
        lines.append("Konuşma metni ve özel içerik bu rapora yazılmaz.")
        return lines.joined(separator: "\n")
    }

    public static func statusLine(version: String, voiceMode: VoiceMode, memoryCount: Int, listening: String) -> String {
        "Sürüm \(version); konuşma modu \(voiceMode.displayName); hafızada \(memoryCount) kayıt." + (listening.isEmpty ? "" : " " + listening)
    }
}
