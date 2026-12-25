import Foundation

public struct HandPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    func distance(_ other: HandPoint) -> Double { ((x - other.x) * (x - other.x) + (y - other.y) * (y - other.y)).squareRoot() }
}

/// One hand in one camera frame. x grows to the user's right, y grows upwards, both in units of the frame height.
/// Only these points leave the camera code; the picture itself is never stored or sent.
public struct HandPose: Equatable, Sendable {
    public enum Joint: String, CaseIterable, Sendable {
        case wrist, thumbTip, indexBase, indexMiddle, indexTip, middleBase, middleMiddle, middleTip
        case ringBase, ringMiddle, ringTip, littleBase, littleMiddle, littleTip
    }
    public enum Shape: Equatable, Sendable { case open, fist, two, other }

    public let points: [Joint: HandPoint]
    public init(points: [Joint: HandPoint]) { self.points = points }

    /// Wrist to the base of the middle finger: the measure for everything else, so distance to the camera does not matter.
    public var palm: Double {
        guard let wrist = points[.wrist], let base = points[.middleBase] else { return 0 }
        return wrist.distance(base)
    }

    /// The middle of the palm. Fingertips are left out: closing the hand must not move the cursor.
    public var center: HandPoint? {
        let used: [Joint] = [.wrist, .indexBase, .middleBase, .ringBase, .littleBase]
        let found = used.compactMap { points[$0] }
        guard found.count == used.count else { return nil }
        return HandPoint(found.reduce(0) { $0 + $1.x } / Double(found.count), found.reduce(0) { $0 + $1.y } / Double(found.count))
    }

    /// Thumb and index fingertips: where they are and how far apart, in palm lengths.
    var pinch: (point: HandPoint, gap: Double)? {
        guard palm > 0, let thumb = points[.thumbTip], let index = points[.indexTip] else { return nil }
        return (HandPoint((thumb.x + index.x) / 2, (thumb.y + index.y) / 2), thumb.distance(index) / palm)
    }

    /// Middle of the four fingertips and how far they are spread, compared with the knuckles. Joined fingers: about 1 or less.
    var tips: (point: HandPoint, spread: Double)? {
        let joints: [Joint] = [.indexTip, .middleTip, .ringTip, .littleTip]
        let found = joints.compactMap { points[$0] }
        guard found.count == 4, let index = points[.indexBase], let little = points[.littleBase] else { return nil }
        let width = max(index.distance(little), 1e-6)
        return (HandPoint(found.reduce(0) { $0 + $1.x } / 4, found.reduce(0) { $0 + $1.y } / 4), found[0].distance(found[3]) / width)
    }

    /// Four straight fingers side by side.
    var isFlat: Bool {
        guard let wrist = points[.wrist], let tips, tips.spread < 1.05 else { return false }
        let fingers: [(Joint, Joint)] = [(.indexMiddle, .indexTip), (.middleMiddle, .middleTip), (.ringMiddle, .ringTip), (.littleMiddle, .littleTip)]
        return fingers.allSatisfy { pair in
            guard let m = points[pair.0], let t = points[pair.1] else { return false }
            return t.distance(wrist) > m.distance(wrist) * 1.12
        }
    }

    public var shape: Shape {
        guard let wrist = points[.wrist], palm > 0 else { return .other }
        let fingers: [(Joint, Joint)] = [(.indexMiddle, .indexTip), (.middleMiddle, .middleTip), (.ringMiddle, .ringTip), (.littleMiddle, .littleTip)]
        var extended = 0, curled = 0
        var ratios: [Double] = []
        for (middle, tip) in fingers {
            guard let m = points[middle], let t = points[tip] else { return .other }
            let ratio = t.distance(wrist) / max(m.distance(wrist), 1e-6)
            ratios.append(ratio)
            if ratio > 1.12 { extended += 1 }
            if ratio < 1.02 { curled += 1 }
        }
        if extended == 4, let index = points[.indexTip], let little = points[.littleTip], let middle = points[.middleTip],
           middle.y > wrist.y, index.distance(little) > palm * 0.55 { return .open }
        // Two fingers up ("V"): index and middle straight, the others closed.
        if let wrist = points[.wrist], let middle = points[.middleTip], middle.y > wrist.y,
           ratios[0] > 1.12, ratios[1] > 1.12, ratios[2] < 1.02, ratios[3] < 1.02 { return .two }
        return curled == 4 ? .fist : .other
    }
}

public enum AirDeckSlot: String, CaseIterable, Sendable {
    case center, up, right, down, left
    public var title: String {
        switch self {
        case .center: return "Orta"
        case .up: return "Yukarı"
        case .right: return "Sağ"
        case .down: return "Aşağı"
        case .left: return "Sol"
        }
    }
}

public enum AirDeckAction: String, CaseIterable, Sendable {
    case playPause, next, previous, louder, quieter, silence, talk, list, nextSlide, previousSlide, nothing

    public var title: String {
        switch self {
        case .playPause: return "Oynat / durdur"
        case .next: return "Sonraki"
        case .previous: return "Önceki"
        case .louder: return "Sesi aç"
        case .quieter: return "Sesi kıs"
        case .silence: return "ATLAS'ı sustur"
        case .talk: return "ATLAS'la konuş"
        case .list: return "Şarkı listesi"
        case .nextSlide: return "Sonraki slayt"
        case .previousSlide: return "Önceki slayt"
        case .nothing: return "Boş"
        }
    }
    public var short: String {
        switch self {
        case .playPause: return "▶︎❙❙"
        case .next: return "▶︎▶︎"
        case .previous: return "◀︎◀︎"
        case .louder: return "Ses +"
        case .quieter: return "Ses −"
        case .silence: return "Sus"
        case .talk: return "Konuş"
        case .list: return "Liste"
        case .nextSlide: return "Slayt ›"
        case .previousSlide: return "‹ Slayt"
        case .nothing: return "–"
        }
    }
    /// Volume keeps changing while the fist is held; everything else happens once per fist.
    public var repeats: Bool { self == .louder || self == .quieter }
}

/// Turns hand poses into events. Nothing happens until an open palm is held still in front of the camera;
/// then a ring opens, the hand moves to a side and a fist selects it.
public struct AirDeckRecognizer {
    public enum Event: Equatable, Sendable { case opened, moved(AirDeckSlot), selected(AirDeckSlot), repeated(AirDeckSlot), closed, stop
        case listOpened, listMoved(Int), listSelected, listBack, listClosed
        case swiped(next: Bool), taught }

    static let holdToOpen = 0.7
    static let holdToStop = 0.45
    static let holdFist = 0.12
    static let repeatEvery = 0.35
    static let lostAfter = 0.9
    static let idleAfter = 6.0
    /// A hand smaller than this is too far away or in the background.
    static let minimumPalm = 0.09
    /// Movement allowed while "still", in palm lengths.
    static let stillness = 0.35

    public private(set) var isOpen = false
    public private(set) var isListing = false
    private var lastStep = 0.0
    private var wentBack = false
    /// Thumb and index held together: the list follows the fingertips.
    private var pinch: (start: HandPoint, anchor: Double, since: Double, moved: Bool)?
    /// Joined fingers: where the fingertips and the palm size were when it began. Tilting away from there scrolls.
    private var flat: (start: Double, palm: Double)?
    public private(set) var slot: AirDeckSlot = .center
    private var origin: HandPoint?
    private var still: (point: HandPoint, since: Double)?
    private var twoSince: (point: HandPoint, since: Double)?
    private var lastSeen = 0.0
    private var lastUse = 0.0
    private var fistSince: Double?
    private var lastRepeat = 0.0
    private var selected = false
    /// After closing or stopping, the palm has to go away or change shape before it can start something again.
    private var needsRelease = false

    /// Presentation: no ring on the screen, a sideways sweep turns the slide.
    public var presenting = false { didSet { path = []; sweepBlocked = false } }
    private var path: [(point: HandPoint, at: Double)] = []
    private var sweepBlocked = false
    /// The user's own hand shape.
    public var template: HandTemplate?
    private var taughtSince: (point: HandPoint, since: Double)?
    private var taughtDone = false

    public init() {}

    public mutating func feed(_ pose: HandPose?, now: Double, speaking: Bool = false) -> [Event] {
        guard let pose, pose.palm >= (isListing ? 0.04 : Self.minimumPalm), let center = pose.center else {
            still = nil
            fistSince = nil
            if now - lastSeen > 0.4 { path = []; sweepBlocked = false; flat = nil; taughtSince = nil; taughtDone = false }
            if now - lastSeen > Self.lostAfter {
                needsRelease = false
                if isOpen { return close(release: false) }
                if isListing, now - lastSeen > 1.6 { return closeList() }
            }
            return []
        }
        lastSeen = now
        let shape = pose.shape
        if isListing { return browse(pose, shape, center, now) }
        if !isOpen, !speaking {
            if let hit = taught(pose, center, now) { return hit }
            if presenting { return sweep(shape, center, pose.palm, now) }
        }
        return isOpen ? track(shape, center, pose.palm, now) : wait(shape, center, pose.palm, now, speaking)
    }

    /// The taught shape, held still for 0.6 seconds, fires once until the hand changes shape.
    private mutating func taught(_ pose: HandPose, _ center: HandPoint, _ now: Double) -> [Event]? {
        guard let template, template.matches(pose) else { taughtSince = nil; taughtDone = false; return nil }
        guard !taughtDone else { return [] }
        guard let begun = taughtSince, begun.point.distance(center) <= pose.palm * Self.stillness else { taughtSince = (center, now); return [] }
        guard now - begun.since >= 0.6 else { return [] }
        taughtDone = true
        return [.taught]
    }

    /// An open hand that crosses 1.6 palm lengths sideways within 0.7 seconds. The way back does not count:
    /// the hand has to rest, close or leave the picture first.
    private mutating func sweep(_ shape: HandPose.Shape, _ center: HandPoint, _ palm: Double, _ now: Double) -> [Event] {
        guard shape != .fist, shape != .two, shape == .open || flat != nil || !path.isEmpty else { path = []; if shape == .fist { sweepBlocked = false }; return [] }
        path.append((center, now))
        path.removeAll { now - $0.at > 0.7 }
        if sweepBlocked {
            guard let old = path.first, now - old.at >= 0.45, path.allSatisfy({ $0.point.distance(center) < palm * 0.35 }) else { return [] }
            sweepBlocked = false
            path = [(center, now)]
            return []
        }
        for old in path {
            let dx = center.x - old.point.x, dy = center.y - old.point.y
            guard abs(dx) >= palm * 1.6, abs(dy) < abs(dx) * 0.5 else { continue }
            path = []
            sweepBlocked = true
            return [.swiped(next: dx > 0)]
        }
        return []
    }

    private mutating func wait(_ shape: HandPose.Shape, _ center: HandPoint, _ palm: Double, _ now: Double, _ speaking: Bool) -> [Event] {
        if shape == .two, !speaking {
            needsRelease = false
            guard let begun = twoSince, begun.point.distance(center) <= palm * Self.stillness else { twoSince = (center, now); return [] }
            guard now - begun.since >= 0.5 else { return [] }
            return openList(now: now)
        }
        twoSince = nil
        guard shape == .open else {
            still = nil
            if shape == .fist || shape == .other { needsRelease = false }
            return []
        }
        guard !needsRelease else { return [] }
        guard let begun = still, begun.point.distance(center) <= palm * Self.stillness else {
            still = (center, now)
            return []
        }
        if speaking {
            guard now - begun.since >= Self.holdToStop else { return [] }
            still = nil
            needsRelease = true
            return [.stop]
        }
        guard now - begun.since >= Self.holdToOpen else { return [] }
        isOpen = true
        origin = center
        slot = .center
        still = nil
        fistSince = nil
        selected = false
        lastUse = now
        return [.opened]
    }

    private mutating func track(_ shape: HandPose.Shape, _ center: HandPoint, _ palm: Double, _ now: Double) -> [Event] {
        if shape == .fist {
            lastUse = now
            guard let since = fistSince else { fistSince = now; return [] }
            if !selected {
                guard now - since >= Self.holdFist else { return [] }
                selected = true
                lastRepeat = now
                return [.selected(slot)]
            }
            guard now - lastRepeat >= Self.repeatEvery else { return [] }
            lastRepeat = now
            return [.repeated(slot)]
        }
        fistSince = nil
        guard shape == .open else { return now - lastUse > Self.idleAfter ? close(release: true) : [] }
        selected = false
        guard let origin else { return [] }
        let dx = (center.x - origin.x) / palm, dy = (center.y - origin.y) / palm
        let reach = (dx * dx + dy * dy).squareRoot()
        // Leaving the middle takes a clear movement, returning takes getting close to it again.
        let limit = slot == .center ? 0.7 : 0.5
        let next: AirDeckSlot = reach < limit ? .center : (abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .up : .down))
        if next != slot {
            slot = next
            lastUse = now
            return [.moved(next)]
        }
        return now - lastUse > Self.idleAfter ? close(release: true) : []
    }

    /// Starts browsing the list; also used when a ring slot is set to the list.
    public mutating func openList(now: Double) -> [Event] {
        if isOpen { _ = close(release: false) }
        isListing = true
        origin = nil
        twoSince = nil
        fistSince = nil
        selected = true // a fist that opened the list must not choose its first row
        wentBack = false
        pinch = nil
        flat = nil
        path = []
        sweepBlocked = false
        lastUse = now
        lastStep = now
        return [.listOpened]
    }

    /// Closed by the app, for example after a song was chosen.
    public mutating func endList() { _ = closeList() }

    private mutating func closeList() -> [Event] {
        isListing = false
        pinch = nil
        flat = nil
        path = []
        sweepBlocked = false
        origin = nil
        fistSince = nil
        selected = false
        needsRelease = true
        return [.listClosed]
    }

    static let pinchOn = 0.3, pinchOff = 0.45
    /// Finger travel for one row, in palm lengths: about two centimetres.
    static let rowTravel = 0.22

    /// Joined fingers: tilt the hand forward to go down, lift it to go up, back to the start to rest.
    /// Pinch and move a little: the list follows. Sweep left: back. Sweep right, a short pinch or a fist: choose.
    private mutating func browse(_ pose: HandPose, _ shape: HandPose.Shape, _ center: HandPoint, _ now: Double) -> [Event] {
        let palm = pose.palm
        // A hand tilted towards the camera looks like a fist, so it is read first and never chooses.
        if let held = flat {
            if let tips = pose.tips, shape != .two, !(shape == .open && tips.spread > 1.3) {
                lastUse = now
                if let event = sweep(shape, center, held.palm, now).first, case .swiped(let right) = event {
                    flat = nil
                    return [right ? .listSelected : .listBack]
                }
                let dy = (tips.point.y - held.start) / held.palm, reach = abs(dy)
                guard reach > 0.3, now - lastStep >= (reach < 0.7 ? 0.4 : reach < 1.2 ? 0.2 : 0.1) else { return [] }
                lastStep = now
                return [.listMoved(dy < 0 ? 1 : -1)]
            }
            flat = nil
        }
        if shape == .fist {
            pinch = nil
            path = []
            guard let since = fistSince else { fistSince = now; return [] }
            guard !selected, now - since >= Self.holdFist else { return [] }
            selected = true
            lastUse = now
            return [.listSelected]
        }
        fistSince = nil
        if let tips = pose.pinch, tips.gap < (pinch == nil ? Self.pinchOn : Self.pinchOff) {
            selected = false
            path = []
            lastUse = now
            guard var held = pinch else { pinch = (tips.point, tips.point.y, now, false); return [] }
            defer { pinch = held }
            let dx = (tips.point.x - held.start.x) / palm, dy = (tips.point.y - held.start.y) / palm
            if !wentBack, dx < -0.9, abs(dx) > abs(dy) * 1.5 {
                wentBack = true
                held.moved = true
                return [.listBack]
            }
            guard !wentBack else { return [] }
            let rows = Int((held.anchor - tips.point.y) / (palm * Self.rowTravel))
            if rows != 0 {
                held.anchor -= Double(rows) * palm * Self.rowTravel
                held.moved = true
                lastStep = now
                return [.listMoved(rows)]
            }
            // Held well away from where the pinch began: long lists keep running.
            guard abs(dy) > 0.9, now - lastStep >= 0.15 else { return [] }
            lastStep = now
            return [.listMoved(dy < 0 ? 1 : -1)]
        }
        if let held = pinch {
            pinch = nil
            wentBack = false
            let time = now - held.since
            if !held.moved, time >= 0.1, time <= 0.45 {
                lastUse = now
                return [.listSelected]
            }
        }
        guard shape == .open || pose.isFlat || !path.isEmpty else { return now - lastUse > 12 ? closeList() : [] }
        selected = false
        if let event = sweep(shape, center, palm, now).first, case .swiped(let right) = event {
            lastUse = now
            return [right ? .listSelected : .listBack]
        }
        if !sweepBlocked, pose.isFlat, let tips = pose.tips {
            flat = (tips.point.y, palm)
            lastUse = now
            return []
        }
        return now - lastUse > 12 ? closeList() : []
    }

    private mutating func close(release: Bool) -> [Event] {
        isOpen = false
        origin = nil
        still = nil
        fistSince = nil
        selected = false
        slot = .center
        needsRelease = release
        return [.closed]
    }
}

extension Settings {
    /// Camera hand control. Off until the user switches it on; the camera runs only while it is on.
    public var airDeck: Bool {
        get { defaults.bool(forKey: "airDeck") }
        set { defaults.set(newValue, forKey: "airDeck") }
    }

    public static let airDeckDefaults: [AirDeckSlot: AirDeckAction] = [.center: .playPause, .up: .louder, .down: .quieter, .right: .next, .left: .previous]

    public func airDeckAction(_ slot: AirDeckSlot) -> AirDeckAction {
        defaults.string(forKey: "airDeck." + slot.rawValue).flatMap(AirDeckAction.init(rawValue:)) ?? Self.airDeckDefaults[slot] ?? .nothing
    }

    public func setAirDeckAction(_ action: AirDeckAction, for slot: AirDeckSlot) {
        defaults.set(action.rawValue, forKey: "airDeck." + slot.rawValue)
    }
}
