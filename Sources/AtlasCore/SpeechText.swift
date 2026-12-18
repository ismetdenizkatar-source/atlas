import Foundation
public enum SpeechText {
    public static func forSpeech(_ text: String) -> String { text }
    public static func chunks(_ text: String, maxLength: Int = 220) -> [String] { [text] }
}
