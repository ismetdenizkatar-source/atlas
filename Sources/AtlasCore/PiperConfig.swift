import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
public enum VoiceChoice: String, CaseIterable {
    case fahrettin = "tr_TR-fahrettin-medium", fettah = "tr_TR-fettah-medium", dfki = "tr_TR-dfki-medium"
    public var displayName: String { "" }
}
public enum VoiceSpeed: String, CaseIterable {
    case slow, normal, fast
    public var lengthScale: Double { 0 }
    public var displayName: String { "" }
}
public struct PiperPaths {
    public init(base: URL) {}
    public var python: URL { URL(fileURLWithPath: "/") }
    public var voices: URL { URL(fileURLWithPath: "/") }
    public func isInstalled(fileExists: (String) -> Bool) -> Bool { false }
    public func serverArguments(voice: VoiceChoice, port: Int) -> [String] { [] }
}
public enum PiperRequest {
    public static func synthesize(text: String, voice: VoiceChoice, speed: VoiceSpeed, port: Int) -> URLRequest { URLRequest(url: URL(string: "http://x")!) }
    public static func health(port: Int) -> URLRequest { URLRequest(url: URL(string: "http://x")!) }
}
