import Foundation

/// Notices the user talking over ATLAS. ATLAS knows how loud its own voice should arrive at the microphone;
/// when something is louder, it first turns its own voice down. If the sound goes down too it was only echo.
/// If it stays, somebody is really talking and is now heard clearly.
public struct BargeInDetector {
    public enum Action: Equatable { case none, duck, restore, verify, pause }
    public static let duckedVolume: Float = 0.2
    static let frame = 320 // 20 ms at 16 kHz
    private static let step = 0.02

    private enum State { case watching, testing, hearing, waiting }
    private var state = State.watching
    /// Microphone level per unit of ATLAS's own level. Learned while it speaks and kept between answers.
    private var coupling: Double?
    private var learning: [Double] = []
    private var noise = 0.0015
    private var hits: [Bool] = []
    private var time = 0.0
    private var stateStart = 0.0
    private var coolUntil = 0.0
    private var tested = 0
    private var external = 0
    private var quiet = 0.0
    private var onset = 0.0
    /// Seconds from the first sound of the user to silence, at the last pause.
    public private(set) var reaction = 0.0
    public var noiseLevel: Double { noise }
    private var power: Float = 0
    private var count = 0

    public init() {}
    /// Numbers for the health report: how much of ATLAS's own voice is left in the microphone, and the room's noise.
    public var measured: String {
        (coupling.map { "yankı oranı " + String(format: "%.2f", $0) } ?? "yankı henüz ölçülmedi") + ", oda gürültüsü " + String(format: "%.4f", noise)
    }
    public var isDucked: Bool { state != .watching }

    /// A new answer: forget the moment, keep what was learned about the room.
    public mutating func reset() {
        enter(.watching)
        hits = []
        coolUntil = 0
        power = 0
        count = 0
    }

    /// The words were not meant for ATLAS (or were echo after all): speak on, and be a little less sensitive.
    public mutating func rejected() {
        coupling = coupling.map { $0 * 1.15 }
        enter(.watching)
        coolUntil = time + 1
    }

    private mutating func enter(_ new: State) {
        state = new
        stateStart = time
        hits = []
        tested = 0
        external = 0
        quiet = 0
    }

    /// `playing` is ATLAS's own level around this moment at full volume; nil when it cannot be known (Mac voice).
    /// `pausing`: fall silent as soon as the sound proves not to be ATLAS itself, before knowing what was said.
    public mutating func push(_ samples: [Float], playing: Double?, pausing: Bool = false) -> Action {
        var result = Action.none
        for sample in samples {
            power += sample * sample
            count += 1
            guard count == Self.frame else { continue }
            let level = Double((power / Float(count)).squareRoot())
            power = 0
            count = 0
            let action = feed(level.isFinite ? level : 0, playing: playing, pausing: pausing)
            if action != .none { result = action }
        }
        return result
    }

    private mutating func feed(_ level: Double, playing: Double?, pausing: Bool) -> Action {
        time += Self.step
        let own = playing ?? 0.05
        let ducked = Double(Self.duckedVolume)
        switch state {
        case .watching:
            if own < 0.004 { noise += (level - noise) * (level < noise ? 0.2 : 0.01) }
            guard let gain = coupling else {
                if own > 0.01 { learning.append(level / own) }
                if learning.count >= 25 { coupling = learning.sorted()[22] }
                return .none
            }
            let hit = level > max(gain * own * 1.25, noise * 3, 0.004)
            hits.append(hit)
            if hits.count > 8 { hits.removeFirst() }
            if !hit, own > 0.01 {
                let ratio = level / own
                coupling = gain + (ratio < gain ? (max(ratio, gain * 0.5) - gain) * 0.0015 : (ratio - gain) * 0.15)
            }
            guard hits.filter({ $0 }).count >= 5, time >= coolUntil else { return .none }
            onset = time - Double(hits.count - (hits.firstIndex(of: true) ?? 0)) * Self.step
            // The Mac voice cannot be turned down, so there is nothing to test: let the transcript decide.
            enter(playing == nil ? .hearing : .testing)
            return playing == nil ? .none : .duck
        case .testing:
            guard time - stateStart >= 0.14 else { return .none } // the lower volume needs a moment to arrive
            tested += 1
            if level > max((coupling ?? 1) * own * ducked * 2.2, noise * 3, 0.004) { external += 1 }
            if external >= 6 { reaction = time - onset; enter(.hearing); return pausing ? .pause : .none }
            guard tested >= 20 else { return .none }
            coupling = coupling.map { $0 * 1.4 }
            enter(.watching)
            coolUntil = time + 1.5
            return .restore
        case .hearing:
            let echo = (coupling ?? 1) * own * (playing == nil ? 1.25 : ducked * 1.8)
            quiet = level <= max(echo, noise * 2.5, 0.003) ? quiet + Self.step : 0
            guard quiet >= 0.35 || time - stateStart > 2.4 else { return .none }
            enter(.waiting)
            return .verify
        case .waiting:
            return .none
        }
    }
}

/// What the user said over ATLAS. Whisper may also have caught a few of ATLAS's own words in front.
public enum BargeInText: Equatable {
    case ignore, stop, command(String)

    private static let stops: Set<String> = ["dur", "sus", "bekle", "yeter", "tamam", "kes", "stop", "hayır", "yok", "tamamdır", "anladım"]

    private static func soundsLikeAtlas(_ word: String) -> Bool {
        word.contains("atlas") || ["etlas", "atlıs", "atlaz", "adlas", "atlaş", "aetlas"].contains(word)
    }

    private static let nods: Set<String> = ["hı", "hıhı", "hım", "hmm", "hm", "mm", "aa", "ee", "evet", "aynen", "he", "hee", "oha", "vay"]

    /// ATLAS already fell silent because somebody spoke. Any real words count now, with or without its name;
    /// only noise, a nod, or ATLAS's own words let it go on.
    public static func decidePaused(_ transcript: String?, playback: String) -> BargeInText {
        guard let transcript, let clean = TranscriptFilter.clean(transcript) else { return .ignore }
        // Speech that could not be made out, such as a short "dur": stay quiet and listen.
        if clean == "[ses belirsiz]" { return .stop }
        let folded = WakeWord.fold(clean)
        let strict = decide(transcript, playback: playback)
        guard strict == .ignore else { return strict }
        let words = folded.split(separator: " ").map(String.init)
        guard !words.isEmpty, !words.allSatisfy(nods.contains) else { return .ignore }
        let own = Set(WakeWord.fold(playback).split(separator: " ").map(String.init))
        let foreign = words.filter { !own.contains($0) }
        guard foreign.count * 2 > words.count else { return .ignore }
        return .command(clean)
    }

    public static func decide(_ transcript: String?, playback: String) -> BargeInText {
        guard let transcript, let clean = TranscriptFilter.clean(transcript), clean != "[ses belirsiz]" else { return .ignore }
        let original = clean.split(separator: " ").map(String.init)
        let words = original.map { WakeWord.fold($0) }
        let own = WakeWord.fold(playback)
        let ownWords = Set(own.split(separator: " ").map(String.init))
        func rest(after index: Int) -> String {
            original.dropFirst(index).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;-…!"))
        }
        func judge(_ text: String) -> BargeInText {
            if text.isEmpty { return .stop }
            if WakeWord.isHold(text) { return .command(text) }
            let left = WakeWord.fold(text).split(separator: " ").map(String.init)
            return left.allSatisfy({ stops.contains($0) || ["artık", "lütfen", "atlas", "konuşma"].contains($0) }) ? .stop : .command(text)
        }
        // "Atlas" from ATLAS's own sentence is not the user calling.
        if !ownWords.contains(where: soundsLikeAtlas), let index = words.lastIndex(where: soundsLikeAtlas) {
            return judge(rest(after: index + 1))
        }
        // Without the name only a clear stop word at the start counts, and never one ATLAS is saying itself.
        guard let first = words.first, stops.contains(first), !ownWords.contains(first) else { return .ignore }
        return judge(original.joined(separator: " "))
    }
}

extension PlaybackReference {
    /// ATLAS's own loudness around `position`, looking back a little because sound takes time to reach the microphone.
    public func level(at position: TimeInterval) -> Double {
        guard position.isFinite else { return 0 }
        let first = max(0, Int((position - 0.36) / 0.02)), last = min(envelope.count - 1, Int((position + 0.04) / 0.02))
        guard first <= last else { return 0 }
        return Double(envelope[first...last].max() ?? 0)
    }

    static func makeEnvelope(_ samples: ArraySlice<Float>) -> [Float] {
        stride(from: samples.startIndex, to: samples.endIndex, by: 80).map { start in
            let part = samples[start..<min(start + 80, samples.endIndex)]
            return (part.reduce(Float.zero) { $0 + $1 * $1 } / Float(part.count)).squareRoot()
        }
    }
}
