import Foundation

public enum SlideCommand: Equatable {
    case next, previous, modeOn, modeOff

    public static func parse(_ input: String) -> SlideCommand? {
        var text = input
        if case .command(let rest) = WakeWord.parse(text) { text = rest }
        let q = WakeWord.fold(text)
        if ["sonraki slayt", "sonraki slayta geç", "sıradaki slayt", "slaytı ilerlet"].contains(q) { return .next }
        if ["önceki slayt", "önceki slayta dön", "önceki slayta geç", "slaytı geri al"].contains(q) { return .previous }
        if ["sunum modu", "sunum modunu aç", "sunum moduna geç", "sunuma başlıyorum"].contains(q) { return .modeOn }
        if ["sunum modunu kapat", "sunum modundan çık", "sunum bitti"].contains(q) { return .modeOff }
        return nil
    }

    /// Only these two apps are asked to turn a slide, through their own scripting commands; no key presses.
    public static func script(bundle: String, next: Bool) -> String? {
        let id = bundle.lowercased()
        if id == "com.microsoft.powerpoint" {
            return "tell application id \"\(bundle)\" to go to \(next ? "next" : "previous") slide (slide show view of slide show window 1)"
        }
        if id.hasPrefix("com.apple."), id.hasSuffix(".keynote") {
            return "tell application id \"\(bundle)\" to show \(next ? "next" : "previous")"
        }
        return nil
    }
}

/// A hand shape the user taught: only the positions of 14 points relative to the wrist, never a picture.
public struct HandTemplate: Codable, Equatable, Sendable {
    public let points: [String: [Double]]

    public enum Problem: Error, Equatable {
        case unseen, unsteady, reserved
        public var text: String {
            switch self {
            case .unseen: return "Elini yeterince göremedim. Elini kameraya yaklaştırıp ışığı aç ve yeniden dene."
            case .unsteady: return "Elin hareket etti. Şekli iki saniye sabit tutup yeniden dene."
            case .reserved: return "Bu şekil zaten kullanılıyor (açık avuç, yumruk ya da 👌). Başka bir şekil seç, örneğin 👍 ya da 🤙."
            }
        }
    }

    static func features(_ pose: HandPose) -> [String: [Double]]? {
        guard pose.palm > 0, let wrist = pose.points[.wrist] else { return nil }
        var result: [String: [Double]] = [:]
        for (joint, p) in pose.points where joint != .wrist { result[joint.rawValue] = [(p.x - wrist.x) / pose.palm, (p.y - wrist.y) / pose.palm] }
        return result.count >= 11 && result[HandPose.Joint.thumbTip.rawValue] != nil ? result : nil
    }

    private static func gap(_ a: [String: [Double]], _ b: [String: [Double]]) -> (mean: Double, most: Double)? {
        let all = a.compactMap { key, p -> Double? in
            guard let q = b[key], p.count == 2, q.count == 2 else { return nil }
            return ((p[0] - q[0]) * (p[0] - q[0]) + (p[1] - q[1]) * (p[1] - q[1])).squareRoot()
        }
        guard all.count >= 11 else { return nil }
        return (all.reduce(0, +) / Double(all.count), all.max() ?? 0)
    }

    public static func learn(_ poses: [HandPose]) -> Result<HandTemplate, Problem> {
        let good = poses.filter { features($0) != nil }
        guard good.count >= 10, good.count * 2 >= poses.count else { return .failure(.unseen) }
        // Shapes that already mean something stay out. A fist counts only with the thumb tucked in, so 👍 can be taught.
        let taken = good.filter { pose in
            switch pose.shape {
            case .open, .ok: return true
            case .fist: return !thumbOut(pose)
            case .two, .other: return false
            }
        }
        guard taken.count * 3 < good.count else { return .failure(.reserved) }
        let all = good.compactMap(features)
        var mean: [String: [Double]] = [:]
        for joint in HandPose.Joint.allCases {
            let seen = all.compactMap { $0[joint.rawValue] }
            guard seen.count * 2 >= all.count else { continue }
            let xs = seen.map { $0[0] }.sorted(), ys = seen.map { $0[1] }.sorted()
            mean[joint.rawValue] = [xs[xs.count / 2], ys[ys.count / 2]]
        }
        let near = all.filter { f in gap(mean, f).map { $0.mean < 0.18 && $0.most < 0.5 } ?? false }
        guard near.count * 4 >= all.count * 3 else { return .failure(.unsteady) }
        return .success(HandTemplate(points: mean))
    }

    static func thumbOut(_ pose: HandPose) -> Bool {
        guard let thumb = pose.points[.thumbTip], let index = pose.points[.indexMiddle], let base = pose.points[.indexBase] else { return false }
        return min(thumb.distance(index), thumb.distance(base)) > pose.palm * 0.6
    }

    public func matches(_ pose: HandPose) -> Bool {
        guard pose.shape != .open, pose.shape != .ok, let f = Self.features(pose), let gap = Self.gap(points, f) else { return false }
        return gap.mean < 0.24 && gap.most < 0.55
    }
}

extension Settings {
    public var handTemplate: HandTemplate? {
        get { defaults.data(forKey: "airDeck.template").flatMap { try? JSONDecoder().decode(HandTemplate.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: "airDeck.template") }
            else { defaults.removeObject(forKey: "airDeck.template") }
        }
    }
    /// An AirDeckAction, or "rutin:" and the name of a routine.
    public var handTarget: String {
        get { defaults.string(forKey: "airDeck.templateTarget") ?? AirDeckAction.talk.rawValue }
        set { defaults.set(newValue, forKey: "airDeck.templateTarget") }
    }
}
