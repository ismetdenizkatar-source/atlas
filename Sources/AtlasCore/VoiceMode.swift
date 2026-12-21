import Foundation

/// How much ATLAS says out loud. The full answer is always shown in the chat window.
public enum VoiceMode: String, CaseIterable {
    case balanced, minimal, detailed, silent, night

    public var displayName: String {
        switch self {
        case .balanced: return "Dengeli"
        case .minimal: return "Minimal"
        case .detailed: return "Ayrıntılı"
        case .silent: return "Sessiz"
        case .night: return "Gece"
        }
    }

    /// Characters read aloud before "Devamı ekranda."
    public var spokenBudget: Int {
        switch self {
        case .balanced: return SpeechText.spokenBudget
        case .minimal: return 140
        case .detailed: return 2500
        case .night: return 220
        case .silent: return 0
        }
    }

    public var speaks: Bool { self != .silent }

    /// Multiplies the user's speech volume.
    public var volumeFactor: Float { self == .night ? 0.45 : 1 }

    /// Added to the system prompt of spoken turns so the model writes for the right length.
    public var promptHint: String {
        switch self {
        case .balanced: return "Ses modu: Dengeli. Önce sonucu ver, genelde 1-3 kısa cümle."
        case .minimal: return "Ses modu: Minimal. Yalnızca sonucu söyle; tek kısa cümle, açıklama ekleme."
        case .detailed: return "Ses modu: Ayrıntılı. Kullanıcı ayrıntı seviyesini seçti; gerekçeyi ve adımları anlat, yine de düz cümlelerle."
        case .silent: return "Ses modu: Sessiz. Cevap yalnızca ekranda gösterilecek; ekrandan okunacak gibi yazabilirsin."
        case .night: return "Ses modu: Gece. Kısa, sakin ve alçak sesle söylenecek; tek cümle."
        }
    }
}
