import AppKit

/// An optional small orb above other windows. It mirrors the chat window's orb, can be dragged anywhere,
/// and does not follow the user into full-screen apps.
@MainActor
final class FloatingOrb {
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    private let source: VoiceOrb
    private var panel: NSPanel?

    init(source: VoiceOrb) { self.source = source }

    func setVisible(_ visible: Bool) {
        guard visible else {
            source.mirror = nil
            panel?.orderOut(nil)
            panel = nil
            return
        }
        guard panel == nil else { return }
        let size: CGFloat = 126
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let panel = NSPanel(contentRect: NSRect(x: screen.maxX - size - 16, y: screen.minY + 16, width: size, height: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .ignoresCycle]
        let view = FloatingOrbView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.onClick = { [weak self] in self?.onClick?() }
        view.onDoubleClick = { [weak self] in self?.onDoubleClick?() }
        let orb = VoiceOrb(frame: view.bounds)
        orb.compact = true
        orb.output = { [weak source] in source?.output?() ?? 0 }
        orb.autoresizingMask = [.width, .height]
        view.addSubview(orb)
        panel.contentView = view
        panel.setFrameAutosaveName("ATLASFloatingOrb")
        // A display that is no longer connected must not leave the orb off screen.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - size - 16, y: screen.minY + 16))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        source.mirror = orb
    }
}

/// Click: talk. Double click: open the chat. Drag: move.
@MainActor
private final class FloatingOrbView: NSView {
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    private var pending: Task<Void, Never>?

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pending?.cancel()
        if event.clickCount == 2 { onDoubleClick?(); return }
        guard let window else { return }
        let before = window.frame.origin
        window.performDrag(with: event)
        let after = window.frame.origin
        guard abs(after.x - before.x) < 3, abs(after.y - before.y) < 3 else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled else { return }
            self?.onClick?()
        }
    }
}
