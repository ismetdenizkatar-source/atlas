import AppKit
import AtlasCore

/// The chat window: transcript, input field, send button, status line.
@MainActor
final class ChatWindowController: NSWindowController {
    var conversation: Conversation?
    var onNeedSettings: (() -> Void)?
    var onTalk: (() -> Void)?

    private let scroll = NSTextView.scrollableTextView()
    private var transcript: NSTextView { scroll.documentView as! NSTextView }
    private let input = NSTextField()
    private let sendButton = NSButton(title: "Gönder", target: nil, action: nil)
    private let micButton = NSButton(title: "🎤 Konuş", target: nil, action: nil)
    private let linkButton = NSButton(title: "Sayfayı aç", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "Hazır")
    private var pendingLink: URL?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "ATLAS"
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

        for view in [scroll, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        inputRow.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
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
        statusLabel.stringValue = text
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
            .foregroundColor: NSColor.secondaryLabelColor,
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
        sendButton.isEnabled = !waiting
        statusLabel.stringValue = waiting ? "Düşünüyorum…" : "Hazır"
        if !waiting { focusInput() }
    }

    @objc private func send() {
        guard let conversation else {
            showInfo(AtlasError.missingKey.turkishMessage, link: nil)
            onNeedSettings?()
            return
        }
        guard !conversation.isWaiting else { return }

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
            append("SEN", text)
            setWaiting(true)
            Task { @MainActor in
                defer { self.setWaiting(false) }
                do {
                    let reply = try await conversation.send(text)
                    if !reply.isEmpty { self.append("ATLAS", reply) }
                } catch let error as AtlasError {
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
