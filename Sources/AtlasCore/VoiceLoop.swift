import Foundation
public protocol Listener: AnyObject {
    func listen(timeout: TimeInterval) async -> String?
    func stop()
}
public protocol Speaker: AnyObject {
    func speak(_ text: String) async
    func stop()
}
public enum VoiceEvent: Equatable { case listening, heard(String), thinking, replied(String), speaking, info(String), ended }
@MainActor
public final class VoiceLoop {
    public init(listener: Listener, speaker: Speaker, respond: @escaping (String) async throws -> String,
                onEvent: @escaping (VoiceEvent) -> Void, now: @escaping () -> Date = Date.init) {}
    public var isRunning: Bool { true }
    public func runConversation(firstCommand: String?) async {}
    public func runListeningMode(until deadline: Date?) async {}
    public func cancel() {}
}
