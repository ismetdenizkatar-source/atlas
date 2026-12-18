import Foundation
public enum WakeWord {
    public enum Result: Equatable { case none, wakeOnly, command(String) }
    public static func parse(_ transcript: String) -> Result { .none }
    public static func isEnd(_ utterance: String) -> Bool { false }
}
