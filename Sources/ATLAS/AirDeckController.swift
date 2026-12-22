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
    var isSpeaking: (() -> Bool)?
    var silence: (() -> Void)?
    var onStatus: ((String) -> Void)?
    private(set) var status = "kapalı" { didSet { onStatus?(status) } }

    private let settings: Settings
    private var camera: HandCamera?
    private var recognizer = AirDeckRecognizer()
    private let ring = AirDeckRing()
    private var working = false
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
        status = "kamera açılıyor"
        camera.start { [weak self] ok in
            Task { @MainActor in
                guard let self, self.epoch == current else { return }
                self.status = ok ? "açık ✓ Kameraya açık avucunu göster" : "kamera açılamadı"
                if !ok { self.camera = nil }
            }
        }
    }

    func stop() {
        epoch += 1
        camera?.stop()
        camera = nil
        recognizer = AirDeckRecognizer()
        ring.hide()
        status = "kapalı"
    }

    private func feed(_ pose: HandPose?, _ current: Int) {
        guard current == epoch, camera != nil else { return }
        for event in recognizer.feed(pose, now: ProcessInfo.processInfo.systemUptime, speaking: isSpeaking?() ?? false) {
            switch event {
            case .stop: silence?()
            case .opened: ring.show(AirDeckSlot.allCases.map { ($0, settings.airDeckAction($0)) })
            case .moved(let slot): ring.highlight(slot, chosen: false)
            case .selected(let slot):
                ring.highlight(slot, chosen: true)
                run(settings.airDeckAction(slot))
            case .repeated(let slot):
                let action = settings.airDeckAction(slot)
                if action.repeats { run(action) }
            case .closed: ring.hide()
            }
        }
    }

    private func run(_ action: AirDeckAction) {
        guard action != .nothing, !working else { return }
        if action == .silence { silence?(); return }
        working = true
        Task {
            await perform?(action)
            working = false
        }
    }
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
