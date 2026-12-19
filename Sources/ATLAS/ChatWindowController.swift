import AppKit
import AtlasCore

/// The chat window: transcript, input field, send button, status line.
@MainActor
final class ChatWindowController: NSWindowController {
    let orb = VoiceOrb()
    var conversation: Conversation?
    var onNeedSettings: (() -> Void)?
    var stopMicrophone: (() -> Void)?
    var voiceStatus: (() -> String)?
    private var currentVoiceStatus = "Hazır"
    var onTalk: (() -> Void)?

    private let scroll = NSTextView.scrollableTextView()
    private var transcript: NSTextView { scroll.documentView as! NSTextView }
    private let input = NSTextField()
    private let sendButton = NSButton(title: "Gönder", target: nil, action: nil)
    private let micButton = NSButton(title: "Konuş", target: nil, action: nil)
    private let linkButton = NSButton(title: "Sayfayı aç", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "Hazır")
    private var pendingLink: URL?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 490, height: 685),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "ATLAS   ·   BruPer Labs"
        window.appearance = NSAppearance(named:.darkAqua)
        window.backgroundColor = NSColor(calibratedRed:0.05,green:0.07,blue:0.055,alpha:1)
        window.minSize = NSSize(width: 360, height: 400)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        build()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard let content = window?.contentView else { return }

        transcript.isEditable = false
        transcript.drawsBackground = false
        scroll.drawsBackground = false
        transcript.isSelectable = true
        transcript.textContainerInset = NSSize(width: 10, height: 10)
        transcript.font = .systemFont(ofSize: 14)

        input.placeholderString = "ATLAS'a yaz…"
        input.target = self
        input.action = #selector(send)
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sendButton.target = self
        sendButton.action = #selector(send)
        sendButton.bezelStyle = .rounded
        micButton.target = self
        micButton.action = #selector(talk)
        micButton.bezelStyle = .rounded
        micButton.toolTip = "Sesle konuş (⌥Space)"
        linkButton.target = self
        linkButton.action = #selector(openLink)
        linkButton.bezelStyle = .rounded
        linkButton.isHidden = true
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor

        let inputRow = NSStackView(views: [input, sendButton, micButton])
        inputRow.orientation = .horizontal
        inputRow.spacing = 8

        let bottom = NSStackView(views: [linkButton, inputRow, statusLabel])
        bottom.orientation = .vertical
        bottom.alignment = .leading
        bottom.spacing = 6

        for view in [orb, scroll, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        inputRow.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            orb.topAnchor.constraint(equalTo:content.topAnchor),
            orb.heightAnchor.constraint(equalToConstant:142),
            orb.widthAnchor.constraint(equalTo:content.widthAnchor),
            orb.centerXAnchor.constraint(equalTo:content.centerXAnchor),
            scroll.topAnchor.constraint(equalTo:orb.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -10),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            inputRow.widthAnchor.constraint(equalTo: bottom.widthAnchor),
        ])
    }

    func setStatus(_ text: String) {
        currentVoiceStatus = text
        statusLabel.stringValue = text
        orb.update(text)
    }

    func focusInput() {
        window?.makeFirstResponder(input)
    }

    func newConversation() {
        conversation?.reset()
        transcript.string = ""
        hideLink()
    }

    func append(_ speaker: String, _ text: String) {
        guard let storage = transcript.textStorage else { return }
        storage.append(NSAttributedString(string: speaker + "\n", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 11),
            .foregroundColor: speaker == "ATLAS" ? NSColor(calibratedRed:0.78,green:0.98,blue:0.48,alpha:1) : NSColor.secondaryLabelColor,
        ]))
        storage.append(NSAttributedString(string: text + "\n\n", attributes: [
            .font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.labelColor,
        ]))
        transcript.scrollToEndOfDocument(nil)
    }

    private func showInfo(_ message: String, link: URL?) {
        append("BİLGİ", message)
        pendingLink = link
        linkButton.isHidden = link == nil
    }

    private func hideLink() {
        pendingLink = nil
        linkButton.isHidden = true
    }

    private func setWaiting(_ waiting: Bool) {
        input.isEnabled = !waiting
        sendButton.title = waiting ? "Durdur" : "Gönder"
        statusLabel.stringValue = waiting ? "Düşünüyorum…" : currentVoiceStatus
        orb.update(statusLabel.stringValue)
        if !waiting { focusInput() }
    }

    @objc private func send() {
        if WakeWord.microphoneOff(input.stringValue), let stopMicrophone {
            append("SEN · YAZI", input.stringValue)
            input.stringValue = ""
            stopMicrophone()
            append("ATLAS", VoiceLoop.microphoneOff)
            return
        }
        guard let conversation else {
            showInfo(AtlasError.missingKey.turkishMessage, link: nil)
            onNeedSettings?()
            return
        }
        guard !conversation.isWaiting else { conversation.cancelPending(); return }

        switch Conversation.check(input.stringValue) {
        case .ignore:
            return
        case .looksLikeKey:
            input.stringValue = ""
            showInfo(Conversation.looksLikeKeyMessage, link: nil)
        case .tooLong:
            showInfo(Conversation.tooLongMessage, link: nil)
        case .ok(let text):
            input.stringValue = ""
            hideLink()
            append("SEN · YAZI", text)
            setWaiting(true)
            Task { @MainActor in
                defer { self.setWaiting(false) }
                do {
                    let reply = try await conversation.send(text, voiceStatus: self.voiceStatus?())
                    if !reply.isEmpty { self.append("ATLAS", reply) }
                } catch is CancellationError { self.append("BİLGİ","İşlem durduruldu.") } catch let error as AtlasError {
                    self.showInfo(error.turkishMessage, link: error.helpLink)
                } catch {
                    self.showInfo(AtlasError.unexpected(status: -1).turkishMessage, link: nil)
                }
            }
        }
    }

    @objc private func talk() {
        onTalk?()
    }

    @objc private func openLink() {
        if let pendingLink { NSWorkspace.shared.open(pendingLink) }
    }
}
