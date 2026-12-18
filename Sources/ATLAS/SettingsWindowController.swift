import AppKit
import AtlasCore

/// Name + Claude key, with a live connection check.
@MainActor
final class SettingsWindowController: NSWindowController {
    var onChange: (() -> Void)?
    var onConnected: (() -> Void)?
    var onTestVoice: (() -> Void)?
    var onVoiceInstalled: (() -> Void)?

    private let settings: Settings
    private let nameField = NSTextField()
    private let keyField = NSSecureTextField()
    private let keyState = NSTextField(labelWithString: "")
    private let result = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Kaydet ve Dene", target: nil, action: nil)
    private let voicePopup = NSPopUpButton()
    private let speedPopup = NSPopUpButton()
    private let installButton = NSButton(title: "Sesi Kur", target: nil, action: nil)
    private let installLabel = NSTextField(wrappingLabelWithString: "")
    private var installer: Process?
    private var lastInstallLine = ""

    init(settings: Settings) {
        self.settings = settings
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 540),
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

        voicePopup.addItems(withTitles: VoiceChoice.allCases.map(\.displayName))
        voicePopup.target = self
        voicePopup.action = #selector(voiceChanged)
        speedPopup.addItems(withTitles: VoiceSpeed.allCases.map(\.displayName))
        speedPopup.target = self
        speedPopup.action = #selector(voiceChanged)
        installButton.target = self
        installButton.action = #selector(installVoice)
        installButton.bezelStyle = .rounded
        installLabel.font = .systemFont(ofSize: 11)
        installLabel.textColor = .secondaryLabelColor

        let voiceRow = NSStackView(views: [NSTextField(labelWithString: "Ses:"), voicePopup, NSTextField(labelWithString: "Hız:"), speedPopup])
        voiceRow.spacing = 8
        let voiceButtons = NSStackView(views: [installButton, button("Sesi Dene", #selector(testVoice))])
        voiceButtons.spacing = 8

        let stack = NSStackView(views: [label("Adın"), nameField, label("Claude anahtarı"), keyField, keyState, actions, links, result,
                                        label("Ses"), voiceRow, voiceButtons, installLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(14, after: nameField)
        stack.setCustomSpacing(14, after: keyState)
        stack.setCustomSpacing(18, after: result)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        for field in [nameField, keyField, result, installLabel] {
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
        voicePopup.selectItem(at: VoiceChoice.allCases.firstIndex(of: settings.voice) ?? 0)
        speedPopup.selectItem(at: VoiceSpeed.allCases.firstIndex(of: settings.speed) ?? 1)
        if installer == nil {
            let installed = PiperPaths(base: VoiceController.piperBase).isInstalled(fileExists: FileManager.default.fileExists(atPath:))
            installButton.title = installed ? "Sesi Yeniden Kur" : "Sesi Kur"
            installLabel.stringValue = installed
                ? "Erkek ses kurulu ✓"
                : "Erkek ses (Piper) kurulu değil. Sesi Kur yaklaşık 250 MB indirir ve birkaç dakika sürer. Kurulana kadar ATLAS Mac'in kendi sesini kullanır."
        }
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

    @objc private func voiceChanged() {
        settings.voice = VoiceChoice.allCases[max(0, voicePopup.indexOfSelectedItem)]
        settings.speed = VoiceSpeed.allCases[max(0, speedPopup.indexOfSelectedItem)]
    }

    @objc private func testVoice() {
        voiceChanged()
        onTestVoice?()
    }

    @objc private func installVoice() {
        guard installer == nil else { return }
        guard let script = Bundle.main.url(forResource: "setup-voice", withExtension: "sh") else {
            installLabel.stringValue = "Kurulum dosyası uygulamanın içinde bulunamadı."
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, VoiceController.piperBase.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard let line = lines.last else { return }
            Task { @MainActor in self?.showInstall(line) }
        }
        process.terminationHandler = { [weak self] finished in
            let ok = finished.terminationStatus == 0
            Task { @MainActor in self?.installFinished(ok: ok, pipe: pipe) }
        }
        do {
            try process.run()
        } catch {
            installLabel.stringValue = "Kurulum başlatılamadı."
            return
        }
        installer = process
        lastInstallLine = ""
        installButton.isEnabled = false
        installLabel.textColor = .labelColor
        installLabel.stringValue = "Kurulum başladı…"
    }

    private func showInstall(_ line: String) {
        lastInstallLine = line
        installLabel.stringValue = line
    }

    private func installFinished(ok: Bool, pipe: Pipe) {
        pipe.fileHandleForReading.readabilityHandler = nil
        installer = nil
        installButton.isEnabled = true
        installLabel.textColor = ok ? .labelColor : .systemRed
        installLabel.stringValue = ok
            ? "Ses hazır ✓ \"Sesi Dene\" ile dinleyebilirsin."
            : "Kurulum tamamlanamadı. Son mesaj: \(lastInstallLine). İnternet bağlantını kontrol edip tekrar dene."
        if ok {
            installButton.title = "Sesi Yeniden Kur"
            onVoiceInstalled?()
        }
    }

    @objc private func openKeys() { NSWorkspace.shared.open(URL(string: "https://platform.claude.com/settings/keys")!) }
    @objc private func openBilling() { NSWorkspace.shared.open(URL(string: "https://platform.claude.com/settings/billing")!) }
}
