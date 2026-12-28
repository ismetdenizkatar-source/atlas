import AVFoundation
import AppKit
import AtlasCore
import Vision

/// Finds one hand with Apple's built-in Vision model. No download, no network: frames are dropped right after reading.
enum HandReader {
    private static let names: [(HandPose.Joint, VNHumanHandPoseObservation.JointName)] = [
        (.wrist, .wrist), (.thumbTip, .thumbTip), (.indexBase, .indexMCP), (.indexMiddle, .indexPIP), (.indexTip, .indexTip),
        (.middleBase, .middleMCP), (.middleMiddle, .middlePIP), (.middleTip, .middleTip), (.ringBase, .ringMCP), (.ringMiddle, .ringPIP),
        (.ringTip, .ringTip), (.littleBase, .littleMCP), (.littleMiddle, .littlePIP), (.littleTip, .littleTip),
    ]

    /// Mirrored, so moving the hand to the user's right moves the cursor to the right.
    static func pose(_ handler: VNImageRequestHandler, aspect: Double) -> HandPose? {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 1
        guard (try? handler.perform([request])) != nil, let hand = request.results?.first, hand.confidence > 0.6,
              let found = try? hand.recognizedPoints(.all) else { return nil }
        var points: [HandPose.Joint: HandPoint] = [:]
        for (joint, name) in names {
            guard let p = found[name], p.confidence > 0.3 else { continue }
            points[joint] = HandPoint((1 - Double(p.location.x)) * aspect, Double(p.location.y))
        }
        return HandPose(points: points)
    }
}

/// The camera, on its own queue. Reads about 5 frames a second while no hand is there and 15 while one is.
final class HandCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.bruperlabs.atlas.airdeck")
    private let onPose: @Sendable (HandPose?) -> Void
    private var last = 0.0
    private var lastHand = 0.0

    init(onPose: @escaping @Sendable (HandPose?) -> Void) { self.onPose = onPose }

    func start(_ done: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            session.beginConfiguration()
            session.sessionPreset = .vga640x480
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                session.commitConfiguration()
                done(false)
                return
            }
            session.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { session.commitConfiguration(); done(false); return }
            session.addOutput(output)
            session.commitConfiguration()
            session.startRunning()
            done(session.isRunning)
        }
    }

    func stop() { queue.async { [self] in session.stopRunning() } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - last >= (now - lastHand < 2 ? 1.0 / 16 : 0.2), let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        last = now
        let aspect = Double(CVPixelBufferGetWidth(image)) / Double(max(1, CVPixelBufferGetHeight(image)))
        let pose = HandReader.pose(VNImageRequestHandler(cvPixelBuffer: image, options: [:]), aspect: aspect)
        if pose != nil { lastHand = now }
        onPose(pose)
    }
}

/// Camera hand control: hold up an open palm, a ring opens, move to a side and close the hand.
/// Gestures only reach media, volume and ATLAS's own voice. They cannot press buttons or approve a dialog.
@MainActor
final class AirDeckController {
    var perform: ((AirDeckAction) async -> Void)?
    var performTaught: (() -> Void)?
    /// Collects poses while a gesture is being taught; nothing else reacts meanwhile.
    private var lesson: [HandPose]?
    private(set) var presenting = false
    var isRunning: Bool { camera != nil }
    var isSpeaking: (() -> Bool)?
    var silence: (() -> Void)?
    var onStatus: ((String) -> Void)?
    private(set) var status = "kapalı" { didSet { onStatus?(status) } }

    private let settings: Settings
    private var camera: HandCamera?
    private var recognizer = AirDeckRecognizer()
    private let ring = AirDeckRing()
    private var working = false
    /// First page of the list, and what choosing a row does: another page, or nil when something started playing.
    var firstPage: (() -> DeckPage?)?
    var choose: ((DeckPage, Int) async -> DeckPage?)?
    private let listPanel = AirDeckListPanel()
    private var pages: [DeckPage] = []
    private var epoch = 0

    init(settings: Settings) { self.settings = settings }

    func refresh() {
        if settings.airDeck { if camera == nil { Task { await start() } } } else { stop() }
    }

    private func start() async {
        epoch += 1
        let current = epoch
        status = "kamera izni bekleniyor"
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            status = "kamera izni yok"
            return
        }
        guard current == epoch, settings.airDeck else { return }
        let camera = HandCamera { [weak self] pose in
            Task { @MainActor in self?.feed(pose, current) }
        }
        self.camera = camera
        recognizer.template = settings.handTemplate
        recognizer.presenting = presenting
        status = "kamera açılıyor"
        camera.start { [weak self] ok in
            Task { @MainActor in
                guard let self, self.epoch == current else { return }
                self.status = ok ? "açık ✓ Açık avuç: panel, 👌: şarkı listesi" : "kamera açılamadı"
                if !ok { self.camera = nil }
            }
        }
    }

    func setPresenting(_ on: Bool) {
        presenting = on
        recognizer.presenting = on
        if on { ring.hide(); closeList() }
        if camera != nil { status = on ? "sunum modu ✓ Açık elini sağa savur: sonraki, sola: önceki" : "açık ✓ Açık avuç: panel, 👌: şarkı listesi" }
    }

    /// Three seconds to get ready, then two seconds of holding still.
    func teach(_ progress: (String) -> Void) async -> String {
        guard camera != nil, lesson == nil else { return "Önce AirDeck'i aç, sonra yeniden dene." }
        for left in stride(from: 3, to: 0, by: -1) {
            progress("Hareketini göster: \(left)…")
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        progress("Sabit tut…")
        lesson = []
        try? await Task.sleep(nanoseconds: 2_200_000_000)
        let poses = lesson ?? []
        lesson = nil
        switch HandTemplate.learn(poses) {
        case .success(let template):
            settings.handTemplate = template
            recognizer.template = template
            return "Öğrendim ✓ Bu şekli yarım saniye sabit tutunca seçtiğin işlem çalışır."
        case .failure(let problem): return problem.text
        }
    }

    func forgetGesture() {
        settings.handTemplate = nil
        recognizer.template = nil
    }

    func stop() {
        epoch += 1
        lesson = nil
        camera?.stop()
        camera = nil
        recognizer = AirDeckRecognizer()
        ring.hide()
        closeList()
        status = "kapalı"
    }

    private func feed(_ pose: HandPose?, _ current: Int) {
        guard current == epoch, camera != nil else { return }
        if lesson != nil {
            if let pose { lesson?.append(pose) }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        recognizer.pace = Settings.deckPaces[settings.deckPace].value
        for event in recognizer.feed(pose, now: now, speaking: isSpeaking?() ?? false) {
            switch event {
            case .stop: silence?()
            case .swiped(let next): run(next ? .nextSlide : .previousSlide)
            case .taught: performTaught?()
            case .opened: ring.show(AirDeckSlot.allCases.map { ($0, settings.airDeckAction($0)) })
            case .moved(let slot): ring.highlight(slot, chosen: false)
            case .selected(let slot):
                ring.highlight(slot, chosen: true)
                run(settings.airDeckAction(slot))
            case .repeated(let slot):
                let action = settings.airDeckAction(slot)
                if action.repeats { run(action) }
            case .closed: ring.hide()
            case .listOpened: openList()
            case .listMoved(let step):
                guard !pages.isEmpty, !working else { continue }
                pages[pages.count - 1].list.move(step, at: now)
                listPanel.show(pages[pages.count - 1].list)
            case .listSelected:
                if !pages.isEmpty, !working { pages[pages.count - 1].list.rewind(to: recognizer.choiceBegan - 0.25) }
                selectRow()
            case .listBack:
                guard !working else { continue }
                if pages.count > 1 {
                    pages.removeLast()
                    listPanel.show(pages[pages.count - 1].list)
                } else { closeList() }
            case .listClosed: closeList()
            }
        }
    }

    private func openList() {
        ring.hide()
        guard let page = firstPage?() else { recognizer.endList(); return }
        pages = [page]
        listPanel.show(page.list)
    }

    private func closeList() {
        if recognizer.isListing { recognizer.endList() }
        pages = []
        listPanel.hide()
    }

    private func selectRow() {
        guard let page = pages.last, page.list.rows.indices.contains(page.list.index), !working else { return }
        working = true
        listPanel.show(page.list, busy: true)
        let current = epoch
        Task {
            let next = await choose?(page, page.list.index)
            working = false
            guard epoch == current, recognizer.isListing else { return }
            if let next {
                pages.append(next)
                listPanel.show(next.list)
            } else { closeList() }
        }
    }

    func run(_ action: AirDeckAction) {
        if action == .list {
            _ = recognizer.openList(now: ProcessInfo.processInfo.systemUptime)
            openList()
            return
        }
        guard action != .nothing, !working else { return }
        if action == .silence { silence?(); return }
        working = true
        Task {
            await perform?(action)
            working = false
        }
    }
}

/// A playlist by its own number in Music. Names repeat, and Music can take one emoji name for another.
struct DeckPlaylist {
    let id: String
    let name: String
}

struct DeckPage {
    enum Kind { case playlists([DeckPlaylist], recent: Bool), recent, tracks(DeckPlaylist), options([SongOption]), radios, stations([RadioStation]) }
    let kind: Kind
    var list: DeckList
}

/// The scrolling list. Plain labels, changed only when the marked row changes.
@MainActor
final class AirDeckListPanel {
    private var panel: NSPanel?
    private let title = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private var rows: [NSTextField] = []
    private var bars: [NSView] = []
    private static let size = NSSize(width: 460, height: 372)
    var window: NSWindow? { panel }

    private func build() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let back = NSView(frame: NSRect(origin: .zero, size: Self.size))
        back.wantsLayer = true
        back.layer?.cornerRadius = 18
        back.layer?.backgroundColor = NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.055, alpha: 0.94).cgColor
        title.frame = NSRect(x: 24, y: Self.size.height - 40, width: Self.size.width - 48, height: 22)
        title.font = .boldSystemFont(ofSize: 15)
        title.textColor = NSColor(calibratedRed: 0.78, green: 0.98, blue: 0.48, alpha: 1)
        back.addSubview(title)
        for i in 0..<DeckList.visible {
            let y = Self.size.height - 84 - CGFloat(i) * 38
            let bar = NSView(frame: NSRect(x: 14, y: y, width: Self.size.width - 28, height: 34))
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 9
            let label = NSTextField(labelWithString: "")
            label.frame = NSRect(x: 12, y: 7, width: bar.frame.width - 24, height: 20)
            label.font = .systemFont(ofSize: 15, weight: .medium)
            label.lineBreakMode = .byTruncatingTail
            bar.addSubview(label)
            back.addSubview(bar)
            bars.append(bar)
            rows.append(label)
        }
        hint.frame = NSRect(x: 24, y: 14, width: Self.size.width - 48, height: 18)
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .lightGray
        back.addSubview(hint)
        panel.contentView = back
        return panel
    }

    func show(_ list: DeckList, busy: Bool = false) {
        if panel == nil { panel = build() }
        title.stringValue = list.title + (list.rows.count > DeckList.visible ? "  (\(list.index + 1)/\(list.rows.count))" : "")
        hint.stringValue = busy ? "Açılıyor…" : "☝️ yukarı · ✌️ aşağı · ✊ seç · 👌 geri"
        let window = Array(list.window)
        for i in rows.indices {
            let row = window.indices.contains(i) ? window[i] : nil
            let marked = row == list.index
            rows[i].stringValue = row.map { list.rows[$0] } ?? ""
            rows[i].textColor = marked ? .black : .white
            bars[i].layer?.backgroundColor = marked ? NSColor(calibratedRed: 0.78, green: 0.98, blue: 0.48, alpha: 1).cgColor : NSColor.clear.cgColor
        }
        if let screen = NSScreen.main?.visibleFrame, panel?.isVisible != true {
            panel?.setFrameOrigin(NSPoint(x: screen.midX - Self.size.width / 2, y: screen.midY - Self.size.height / 2))
            panel?.orderFrontRegardless()
        }
    }

    func hide() { panel?.orderOut(nil) }
}

/// The round panel. It never takes focus or clicks.
@MainActor
final class AirDeckRing {
    private var panel: NSPanel?
    private let view = AirDeckRingView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
    var window: NSWindow? { panel }

    func show(_ items: [(AirDeckSlot, AirDeckAction)]) {
        view.items = Dictionary(uniqueKeysWithValues: items)
        view.slot = .center
        view.chosen = false
        if panel == nil {
            let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = view
            self.panel = panel
        }
        if let screen = NSScreen.main?.visibleFrame {
            panel?.setFrameOrigin(NSPoint(x: screen.midX - 150, y: screen.midY - 150))
        }
        panel?.orderFrontRegardless()
        view.needsDisplay = true
    }

    func highlight(_ slot: AirDeckSlot, chosen: Bool) {
        view.slot = slot
        view.chosen = chosen
        view.needsDisplay = true
    }

    func hide() { panel?.orderOut(nil) }
}

private final class AirDeckRingView: NSView {
    var items: [AirDeckSlot: AirDeckAction] = [:]
    var slot: AirDeckSlot = .center
    var chosen = false

    override func draw(_ dirtyRect: NSRect) {
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        let green = NSColor(calibratedRed: 0.78, green: 0.98, blue: 0.48, alpha: 1)
        let outer: CGFloat = 140, inner: CGFloat = 54, gap: CGFloat = 3
        let angles: [(AirDeckSlot, CGFloat)] = [(.right, 0), (.up, 90), (.left, 180), (.down, 270)]
        for (side, angle) in angles {
            let path = NSBezierPath()
            path.appendArc(withCenter: c, radius: outer, startAngle: angle - 45 + gap * 0.4, endAngle: angle + 45 - gap * 0.4)
            path.appendArc(withCenter: c, radius: inner + gap, startAngle: angle + 45 - gap, endAngle: angle - 45 + gap, clockwise: true)
            path.close()
            paint(path, active: slot == side, green)
            let r = (outer + inner) / 2, a = angle * .pi / 180
            text(side, NSPoint(x: c.x + r * cos(a), y: c.y + r * sin(a)), active: slot == side)
        }
        paint(NSBezierPath(ovalIn: NSRect(x: c.x - inner, y: c.y - inner, width: inner * 2, height: inner * 2)), active: slot == .center, green)
        text(.center, c, active: slot == .center)
    }

    private func paint(_ path: NSBezierPath, active: Bool, _ green: NSColor) {
        (active ? green.withAlphaComponent(chosen ? 1 : 0.8) : NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.055, alpha: 0.86)).setFill()
        path.fill()
        green.withAlphaComponent(active ? 1 : 0.35).setStroke()
        path.lineWidth = active && chosen ? 3 : 1
        path.stroke()
    }

    private func text(_ side: AirDeckSlot, _ point: NSPoint, active: Bool) {
        let label = (items[side] ?? .nothing).short as NSString
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                                    .foregroundColor: active ? NSColor.black : NSColor.white]
        let size = label.size(withAttributes: style)
        label.draw(at: NSPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), withAttributes: style)
    }
}
