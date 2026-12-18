import AppKit
import AtlasCore

/// Name + Claude key, with a live connection check.
@MainActor
final class SettingsWindowController: NSWindowController {
    var onChange: (() -> Void)?
    var onConnected: (() -> Void)?

    private let settings: Settings
    private let nameField = NSTextField()
    private let keyField = NSSecureTextField()
    private let keyState = NSTextField(labelWithString: "")
    private let result = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Kaydet ve Dene", target: nil, action: nil)

    init(settings: Settings) {
        self.settings = settings
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.title = "ATLAS Ayarları"
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        build()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .boldSystemFont(ofSize: 12)
        return l
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    private func build() {
        guard let content = window?.contentView else { return }

        nameField.placeholderString = "Örneğin Deniz"
        keyField.placeholderString = "sk-ant-…"
        keyState.font = .systemFont(ofSize: 11)
        keyState.textColor = .secondaryLabelColor
        saveButton.target = self
        saveButton.action = #selector(save)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"

        let actions = NSStackView(views: [saveButton, button("Anahtarı Kaldır", #selector(removeKey))])
        actions.spacing = 8
        let links = NSStackView(views: [button("Anahtar oluştur", #selector(openKeys)), button("Bakiye", #selector(openBilling))])
        links.spacing = 8

        let stack = NSStackView(views: [label("Adın"), nameField, label("Claude anahtarı"), keyField, keyState, actions, links, result])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(14, after: nameField)
        stack.setCustomSpacing(14, after: keyState)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        for field in [nameField, keyField, result] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),
        ])
    }

    func refresh() {
        nameField.stringValue = settings.userName ?? ""
        keyField.stringValue = ""
        keyState.stringValue = settings.hasKey ? "Kayıtlı ✓ (değiştirmek için yenisini yapıştır)" : "Henüz anahtar yok"
        result.stringValue = ""
    }

    private func show(_ message: String, ok: Bool) {
        result.stringValue = message
        result.textColor = ok ? .labelColor : .systemRed
    }

    @objc private func save() {
        settings.userName = nameField.stringValue
        let typed = keyField.stringValue
        if !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                try settings.saveKey(typed)
            } catch {
                show("Anahtar Anahtar Zinciri'ne kaydedilemedi. Bir daha dener misin?", ok: false)
                return
            }
        }
        keyField.stringValue = ""
        onChange?()

        guard let key = settings.apiKey, !key.isEmpty else {
            show(AtlasError.missingKey.turkishMessage, ok: false)
            return
        }
        keyState.stringValue = "Kayıtlı ✓ (değiştirmek için yenisini yapıştır)"
        saveButton.isEnabled = false
        show("Bağlanıyorum…", ok: true)

        let client = ClaudeClient(apiKey: key, transport: URLSessionTransport())
        Task { @MainActor in
            defer { self.saveButton.isEnabled = true }
            do {
                try await client.validateKey()
                self.show("Bağlantı tamam ✓", ok: true)
                self.onConnected?()
            } catch let error as AtlasError {
                self.show(error.turkishMessage, ok: false)
            } catch {
                self.show(AtlasError.unexpected(status: -1).turkishMessage, ok: false)
            }
        }
    }

    @objc private func removeKey() {
        do {
            try settings.removeKey()
            refresh()
            show("Anahtar bu Mac'ten silindi. Anthropic hesabında da iptal etmek istersen \"Anahtar oluştur\" sayfasından yapabilirsin.", ok: true)
            onChange?()
        } catch {
            show("Anahtar silinemedi. Bir daha dener misin?", ok: false)
        }
    }

    @objc private func openKeys() { NSWorkspace.shared.open(URL(string: "https://platform.claude.com/settings/keys")!) }
    @objc private func openBilling() { NSWorkspace.shared.open(URL(string: "https://platform.claude.com/settings/billing")!) }
}
