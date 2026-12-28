import AppKit

@MainActor
final class VoiceOrb: NSView {
    var microphone: Double = 0 { didSet { mirror?.microphone = microphone } }
    /// The floating orb shows exactly what the chat window's orb shows.
    weak var mirror: VoiceOrb? { didSet { mirror?.update(state) } }
    var compact = false { didSet { label.isHidden = compact } }
    /// A normal label. It used to be drawn as text on every animation frame, and that drawing crashed the app (23 December 2026).
    private let label: NSTextField = {
        let field = NSTextField(labelWithString: "A T L A S    /    M 10")
        field.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        field.alignment = .center
        field.setAccessibilityElement(false)
        return field
    }()
    private var tint: NSColor {
        if troubled { return NSColor(calibratedRed: 1.0, green: 0.66, blue: 0.36, alpha: 1) }
        if executing { return NSColor(calibratedRed: 0.52, green: 0.76, blue: 1.0, alpha: 1) }
        if thinking { return NSColor(calibratedRed: 0.47, green: 0.91, blue: 0.82, alpha: 1) }
        return NSColor(calibratedRed: 0.78, green: 0.98, blue: 0.48, alpha: 1)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(label)
        label.textColor = tint
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 2, width: bounds.width, height: 15)
    }
    var output: (() -> Double)?
    private var timer: Timer?
    private var phase = 0.0
    private var energy = 0.0
    private var state = "Hazır"
    private var speaking: Bool { state.hasPrefix("Konuş") }
    private var thinking: Bool { state.hasPrefix("Düşün") || state.hasPrefix("Anlı") }
    private var executing: Bool { state.hasPrefix("İşlem") }
    private var troubled: Bool { ["yenileniyor", "sessiz ·", "yanıt vermedi", "bekleniyor"].contains(where: state.contains) }
    private var listening: Bool { state.hasPrefix("Dinli") || state.hasPrefix("Dinleme") }

    func update(_ status: String) {
        state = status
        setAccessibilityLabel(status)
        label.textColor = tint
        mirror?.update(status)
        needsDisplay = true
        startIfVisible()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(self,selector:#selector(startIfVisible),
                name:NSWindow.didChangeOcclusionStateNotification,object:window)
        }
        startIfVisible()
    }

    @objc private func startIfVisible() {
        timer?.invalidate()
        timer = nil
        guard window?.occlusionState.contains(.visible) == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fps = (speaking || listening || thinking || executing) && !ProcessInfo.processInfo.isLowPowerModeEnabled ? 30.0 : 15.0
        timer = Timer.scheduledTimer(withTimeInterval:1/fps,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.tick(fps) }
        }
    }

    private func tick(_ fps:Double) {
        phase += (thinking || executing ? 2.7 : 1.0)/fps
        let level = speaking ? (output?() ?? 0) : (listening ? microphone : 0)
        energy += ((level.isFinite ? min(1,max(0,level)) : 0)-energy)*0.34
        needsDisplay = true
    }

    override func draw(_ dirtyRect:NSRect) {
        let center = NSPoint(x:bounds.midX,y:bounds.midY+(compact ? 0 : 6))
        let radius = 34 + 2*sin(phase*1.6) + energy*9
        let tint = self.tint
        NSGradient(starting:tint.withAlphaComponent(0.18+energy*0.18),ending:tint.withAlphaComponent(0))?
            .draw(fromCenter:center,radius:0,toCenter:center,radius:radius*1.7,options:[])
        for i in 0..<13 {
            let f = Double(i)/12
            let path = NSBezierPath()
            for j in 0...76 {
                let a = Double(j)*Double.pi/38
                let r = radius*(1+(0.04+energy*0.16)*sin(3*a+phase*3+f*4)+0.04*cos(5*a-phase*2))
                let x = r*cos(a)
                let y = r*sin(a)*(0.15+0.85*f)
                let theta = f*2.6+phase*0.32
                let p = NSPoint(x:center.x+x*cos(theta)-y*sin(theta),y:center.y+x*sin(theta)+y*cos(theta))
                if j == 0 { path.move(to:p) } else { path.line(to:p) }
            }
            tint.withAlphaComponent(0.17+0.53*f).setStroke()
            path.lineWidth = 0.75
            path.stroke()
        }
        tint.setFill()
        for i in 0..<32 {
            let a = Double(i)*2.39996 + phase*0.43
            let r = (thinking || executing ? 52 - (phase*14+Double(i)*7).truncatingRemainder(dividingBy:50) : radius+12+sin(phase+a)*4)
            NSBezierPath(ovalIn:NSRect(x:center.x+r*cos(a),y:center.y+r*sin(a),width:1.6,height:1.6)).fill()
        }
    }
}
