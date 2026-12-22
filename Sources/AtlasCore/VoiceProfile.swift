import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Optional local voice profile. It only lowers the chance that the TV or another person is taken for the user.
/// It is never used to approve anything: approvals always need a click in a dialog.
/// Only an average voice fingerprint is stored, on this Mac; no recording is kept or sent anywhere.
public final class VoiceProfileStore {
    public enum Decision: Equatable { case user, other, unknown }

    public static let sentences = [
        "Hey Atlas", "Atlas, bugün hava nasıl olacak?", "Hey Atlas", "Yarınki programımda neler olduğunu söyler misin?",
        "Bana sevdiğim bir şarkıyı açar mısın, sesi de biraz kıs.", "Hey Atlas, on dakikalık bir zamanlayıcı kur.",
    ]
    public static let minimumSamples = 4
    /// Measured with the CAM++ model on real recordings: other speakers stayed at or below 0.30, the user's
    /// "Hey Atlas" calls were between 0.43 and 0.84. Between the limits ATLAS keeps listening to the user.
    public static let otherBelow = 0.32
    public static let userFrom = 0.45
    /// Very short sounds do not carry enough voice to judge.
    public static let minimumSeconds = 1.4

    private struct Saved: Codable { var version = 1; var center: [Double]; var created: Date }
    private let url: URL
    private var saved: Saved?

    public init(url: URL) {
        self.url = url
        saved = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }

    public var exists: Bool { saved != nil }
    public var created: Date? { saved?.created }

    static func normalized(_ v: [Double]) -> [Double]? {
        let length = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 1e-9, length.isFinite else { return nil }
        return v.map { $0 / length }
    }

    static func similarity(_ a: [Double], _ b: [Double]) -> Double? {
        guard a.count == b.count, let x = normalized(a), let y = normalized(b) else { return nil }
        return zip(x, y).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// False when there are too few samples or they do not sound like one person.
    @discardableResult
    public func enroll(_ samples: [[Double]]) -> Bool {
        let vectors = samples.compactMap(Self.normalized)
        guard vectors.count >= Self.minimumSamples, let size = vectors.first?.count, vectors.allSatisfy({ $0.count == size }) else { return false }
        for i in vectors.indices {
            let others = vectors.indices.filter { $0 != i }.map { vectors[$0] }
            guard let score = Self.similarity(vectors[i], Self.mean(others)), score >= Self.otherBelow else { return false }
        }
        guard let center = Self.normalized(Self.mean(vectors)) else { return false }
        let profile = Saved(center: center.map { ($0 * 100_000).rounded() / 100_000 }, created: Date())
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(profile), (try? data.write(to: url, options: .atomic)) != nil else { return false }
        saved = profile
        return true
    }

    private static func mean(_ vectors: [[Double]]) -> [Double] {
        guard let first = vectors.first else { return [] }
        return first.indices.map { i in vectors.reduce(0) { $0 + $1[i] } / Double(vectors.count) }
    }

    public func delete() {
        saved = nil
        try? FileManager.default.removeItem(at: url)
    }

    public func verdict(_ embedding: [Double], clipSeconds: Double) -> (decision: Decision, similarity: Double?) {
        guard let saved, let score = Self.similarity(saved.center, embedding) else { return (.unknown, nil) }
        if score >= Self.userFrom { return (.user, score) }
        if score < Self.otherBelow, clipSeconds >= Self.minimumSeconds { return (.other, score) }
        return (.unknown, score)
    }
}

extension WhisperRequest {
    /// Bumped whenever atlas_whisper.py changes, so a server left over from an older ATLAS is replaced.
    public static let serverVersion = 3

    /// Asks the local server for a voice fingerprint (127.0.0.1 only).
    public static func speaker(wav: Data, port: Int) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/speaker")!)
        request.httpMethod = "POST"
        request.setValue("audio/wav", forHTTPHeaderField: "content-type")
        request.timeoutInterval = 3
        request.httpBody = wav
        return request
    }

    public static func parseEmbedding(_ data: Data) -> [Double]? {
        guard let values = (try? JSONDecoder().decode(JSONValue.self, from: data))?["embedding"]?.arrayValue else { return nil }
        let numbers = values.compactMap(\.doubleValue)
        return numbers.isEmpty || numbers.count != values.count ? nil : numbers
    }
}

extension PiperPaths {
    public var speakerModel: URL { base.appendingPathComponent("speaker/campplus.onnx") }
    public var speakerMarker: URL { base.appendingPathComponent("speaker.ok") }

    public func isSpeakerModelInstalled(fileExists: (String) -> Bool) -> Bool {
        fileExists(python.path) && fileExists(speakerModel.path) && fileExists(speakerMarker.path)
    }
}
