import AppKit
import AtlasCore

/// Name + Claude key, with a live connection check.
@MainActor
final class SettingsWindowController: NSWindowController {
    var onChange: (() -> Void)?
    var onConnected: (() -> Void)?
    var onTestVoice: (() -> Void)?
    var onVoiceInstalled: (() -> Void)?
    var onListenChanged: (() -> Void)?

    private let settings: Settings
    private let nameField = NSTextField()
    private let keyField = NSSecureTextField()
    private let keyState = NSTextField(labelWithString: "")
    private let result = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Kaydet ve Dene", target: nil, action: nil)
    private let voicePopup = NSPopUpButton()
    private let speedPopup = NSPopUpButton()
    private let modePopup = NSPopUpButton()
    private let volumeSlider = NSSlider(value: 1, minValue: 0.2, maxValue: 1, target: nil, action: nil)
    private let installButton = NSButton(title: "Sesi Kur", target: nil, action: nil)
    private let installLabel = NSTextField(wrappingLabelWithString: "")
    private var installer: Process?
    private var lastInstallLine = ""
    private let listenModelPopup = NSPopUpButton()
    private let launchCheckbox = NSButton(checkboxWithTitle: "ATLAS açılınca dinlemeye başla", target: nil, action: nil)
    private let briefingCheckbox = NSButton(checkboxWithTitle: "Her sabah ilk açılışta sabah özeti oku", target: nil, action: nil)
    private let noiseCheckbox = NSButton(checkboxWithTitle: "Gürültü ve yankı engelleme (deneysel)", target: nil, action: nil)
    private let listenInstallButton = NSButton(title: "Dinlemeyi Kur", target: nil, action: nil)
    private let listenLabel = NSTextField(wrappingLabelWithString: "")
    private let listenRunner = ScriptRunner()
    private let wakeCheckbox = NSButton(checkboxWithTitle: "“Hey Atlas” uyanma modeli (deneysel)", target: nil, action: nil)
    private let wakeInstallButton = NSButton(title: "Hey Atlas'ı Kur", target: nil, action: nil)
    private let wakeLabel = NSTextField(wrappingLabelWithString: "")
    private let wakeRunner = ScriptRunner()
    private let mcpLabel = NSTextField(wrappingLabelWithString: "")
    var mcp: MCPManager? {
        didSet {
            mcp?.onStatus = { [weak self] text in self?.mcpLabel.stringValue = text }
            mcpLabel.stringValue = mcp?.status ?? ""
        }
    }

    init(settings: Settings) {
        self.settings = settings
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 760),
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
        modePopup.addItems(withTitles: VoiceMode.allCases.map(\.displayName))
        modePopup.target = self
        modePopup.action = #selector(voiceChanged)
        volumeSlider.target = self
        volumeSlider.action = #selector(voiceChanged)
        installButton.target = self
        installButton.action = #selector(installVoice)
        installButton.bezelStyle = .rounded
        installLabel.font = .systemFont(ofSize: 11)
        installLabel.textColor = .secondaryLabelColor

        let voiceRow = NSStackView(views: [NSTextField(labelWithString: "Ses:"), voicePopup, NSTextField(labelWithString: "Hız:"), speedPopup])
        voiceRow.spacing = 8
        let modeRow = NSStackView(views: [NSTextField(labelWithString: "Konuşma:"), modePopup, NSTextField(labelWithString: "Ses düzeyi:"), volumeSlider])
        modeRow.spacing = 8
        let voiceButtons = NSStackView(views: [installButton, button("Sesi Dene", #selector(testVoice))])
        voiceButtons.spacing = 8

        listenModelPopup.addItems(withTitles: WhisperModel.allCases.map(\.displayName))
        listenModelPopup.target = self
        listenModelPopup.action = #selector(listenChanged)
        launchCheckbox.target = self
        launchCheckbox.action = #selector(listenChanged)
        briefingCheckbox.target = self
        briefingCheckbox.action = #selector(listenChanged)
        briefingCheckbox.toolTip = "05:00–12:00 arasında, günde bir kez: takvim, hatırlatıcılar ve kısa bir selam."
        noiseCheckbox.target = self
        noiseCheckbox.action = #selector(listenChanged)
        noiseCheckbox.toolTip = "Apple'ın FaceTime'daki yankı engelleme ve gürültü bastırmasını açar. Bazı mikrofonlarda sesi kısabilir; sorun olursa kapat. Dinleme yeniden başlayınca geçerli olur."
        listenInstallButton.target = self
        listenInstallButton.action = #selector(installListen)
        listenInstallButton.bezelStyle = .rounded
        listenLabel.font = .systemFont(ofSize: 11)
        listenLabel.textColor = .secondaryLabelColor
        listenRunner.onLine = { [weak self] line in self?.listenLabel.stringValue = line }
        listenRunner.onFinish = { [weak self] ok, last in self?.listenFinished(ok: ok, last: last) }

        wakeCheckbox.target = self
        wakeCheckbox.action = #selector(listenChanged)
        wakeInstallButton.target = self
        wakeInstallButton.action = #selector(installWake)
        wakeInstallButton.bezelStyle = .rounded
        wakeLabel.font = .systemFont(ofSize: 11)
        wakeLabel.textColor = .secondaryLabelColor
        wakeRunner.onLine = { [weak self] line in self?.wakeLabel.stringValue = line }
        wakeRunner.onFinish = { [weak self] ok, last in self?.wakeFinished(ok: ok, last: last) }

        mcpLabel.font = .systemFont(ofSize: 11)
        mcpLabel.textColor = .secondaryLabelColor
        let mcpButtons = NSStackView(views: [button("Ayar Dosyasını Aç", #selector(openMCP)), button("Yeniden Bağlan", #selector(reloadMCP))])
        mcpButtons.spacing = 8

        let listenRow = NSStackView(views: [NSTextField(labelWithString: "Model:"), listenModelPopup])
        listenRow.spacing = 8

        let stack = NSStackView(views: [label("Adın"), nameField, label("Claude anahtarı"), keyField, keyState, actions, links, result,
                                        label("Ses"), voiceRow, modeRow, voiceButtons, installLabel,
                                        label("Dinleme (Whisper)"), listenRow, launchCheckbox, briefingCheckbox, noiseCheckbox, listenInstallButton, listenLabel,
                                        wakeCheckbox, wakeInstallButton, wakeLabel,
                                        label("Uygulama bağlantıları (MCP, deneysel)"), mcpButtons, mcpLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(14, after: nameField)
        stack.setCustomSpacing(14, after: keyState)
        stack.setCustomSpacing(18, after: result)
        stack.setCustomSpacing(18, after: installLabel)
        stack.setCustomSpacing(18, after: wakeLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // The settings grew taller than a 13" screen: they scroll.
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(stack)
        content.addSubview(scroll)

        for field in [nameField, keyField, result, installLabel, listenLabel, wakeLabel, mcpLabel] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
        ])
    }

    func refresh() {
        nameField.stringValue = settings.userName ?? ""
        keyField.stringValue = ""
        keyState.stringValue = settings.hasKey ? "Kayıtlı ✓ (değiştirmek için yenisini yapıştır)" : "Henüz anahtar yok"
        result.stringValue = ""
        voicePopup.selectItem(at: VoiceChoice.allCases.firstIndex(of: settings.voice) ?? 0)
        speedPopup.selectItem(at: VoiceSpeed.allCases.firstIndex(of: settings.speed) ?? 1)
        modePopup.selectItem(at: VoiceMode.allCases.firstIndex(of: settings.voiceMode) ?? 0)
        volumeSlider.doubleValue = settings.speechVolume
        listenModelPopup.selectItem(at: WhisperModel.allCases.firstIndex(of: settings.whisperModel) ?? 0)
        launchCheckbox.state = settings.listenOnLaunch ? .on : .off
        noiseCheckbox.state = settings.noiseReduction ? .on : .off
        briefingCheckbox.state = settings.morningBriefing ? .on : .off
        wakeCheckbox.state = settings.heyAtlasModel ? .on : .off
        refreshListenStatus()
        if installer == nil {
            let installed = PiperPaths(base: VoiceController.piperBase).isInstalled(fileExists: FileManager.default.fileExists(atPath:))
            installButton.title = installed ? "Sesi Yeniden Kur" : "Sesi Kur"
            installLabel.stringValue = installed
                ? "Erkek ses kurulu ✓"
                : "Erkek ses (Piper) kurulu değil. Sesi Kur yaklaşık 150 MB indirir ve birkaç dakika sürer. Kurulana kadar ATLAS Mac'in kendi sesini kullanır."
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

    private func refreshWakeStatus() {
        guard !wakeRunner.isRunning else { return }
        let installed = PiperPaths(base: VoiceController.piperBase).isWakeModelInstalled(fileExists: FileManager.default.fileExists(atPath:))
        wakeInstallButton.title = installed ? "Hey Atlas'ı Yeniden Kur" : "Hey Atlas'ı Kur"
        wakeLabel.textColor = .secondaryLabelColor
        wakeLabel.stringValue = installed
            ? (settings.heyAtlasModel
                ? "Hey Atlas modeli kurulu ve açık ✓ ATLAS'ı “Hey Atlas” diye uyandır. Whisper yalnızca bundan sonra çalışır."
                : "Hey Atlas modeli kurulu. Kullanmak için yukarıdaki kutuyu işaretle.")
            : "Küçük bir yerel model (yaklaşık 200 KB) yalnızca “Hey Atlas”ı dinler; Whisper her seste çalışmaz, pil ve gecikme azalır. Önce Whisper kurulu olmalı."
    }

    @objc private func installWake() {
        guard let script = Bundle.main.url(forResource: "setup-wake", withExtension: "sh") else {
            wakeLabel.stringValue = "Kurulum dosyası uygulamanın içinde bulunamadı."
            return
        }
        guard wakeRunner.run(script: script, arguments: [VoiceController.piperBase.path]) else {
            wakeLabel.stringValue = "Kurulum başlatılamadı."
            return
        }
        wakeInstallButton.isEnabled = false
        wakeLabel.textColor = .labelColor
        wakeLabel.stringValue = "Kurulum başladı…"
    }

    private func wakeFinished(ok: Bool, last: String) {
        wakeInstallButton.isEnabled = true
        if ok {
            settings.heyAtlasModel = true
            wakeCheckbox.state = .on
            refreshWakeStatus()
            onListenChanged?()
        } else {
            wakeLabel.textColor = .systemRed
            wakeLabel.stringValue = "Kurulum tamamlanamadı. Son mesaj: \(last). Whisper kurulu mu ve internet bağlı mı, kontrol edip tekrar dene."
        }
    }

    private func refreshListenStatus() {
        refreshWakeStatus()
        guard !listenRunner.isRunning else { return }
        let installed = PiperPaths(base: VoiceController.piperBase)
            .isWhisperInstalled(settings.whisperModel, fileExists: FileManager.default.fileExists(atPath:))
        listenInstallButton.title = installed ? "Dinlemeyi Yeniden Kur" : "Dinlemeyi Kur"
        listenLabel.textColor = .secondaryLabelColor
        listenLabel.stringValue = installed
            ? "Whisper kurulu ✓ Türkçe-İngilizce karışık konuşmayı anlar, ses Mac'ten çıkmaz, \"Atlas\" dinlemesi süresizdir."
            : "Whisper kurulu değil. Kurulunca ATLAS Türkçe-İngilizce karışık konuşmayı çok daha iyi anlar ve sürekli \"Atlas\" dinler. Seçili model indirilir; birkaç dakika sürer."
    }

    @objc private func listenChanged() {
        settings.whisperModel = WhisperModel.allCases[max(0, listenModelPopup.indexOfSelectedItem)]
        settings.listenOnLaunch = launchCheckbox.state == .on
        settings.noiseReduction = noiseCheckbox.state == .on
        settings.morningBriefing = briefingCheckbox.state == .on
        settings.heyAtlasModel = wakeCheckbox.state == .on
        refreshListenStatus()
        onListenChanged?()
    }

    @objc private func installListen() {
        guard let script = Bundle.main.url(forResource: "setup-listen", withExtension: "sh") else {
            listenLabel.stringValue = "Kurulum dosyası uygulamanın içinde bulunamadı."
            return
        }
        let model = settings.whisperModel
        guard listenRunner.run(script: script, arguments: [VoiceController.piperBase.path, model.repo, model.rawValue]) else {
            listenLabel.stringValue = "Kurulum başlatılamadı."
            return
        }
        listenInstallButton.isEnabled = false
        listenModelPopup.isEnabled = false
        listenLabel.textColor = .labelColor
        listenLabel.stringValue = "Kurulum başladı…"
    }

    private func listenFinished(ok: Bool, last: String) {
        listenInstallButton.isEnabled = true
        listenModelPopup.isEnabled = true
        if ok {
            refreshListenStatus()
            listenLabel.textColor = .labelColor
            listenLabel.stringValue = "Dinleme hazır ✓ Menüden Dinleme Modu'nu açabilir ya da ⌥Space ile konuşabilirsin."
            onListenChanged?()
        } else {
            listenLabel.textColor = .systemRed
            listenLabel.stringValue = "Kurulum tamamlanamadı. Son mesaj: \(last). İnternet bağlantını kontrol edip tekrar dene."
        }
    }

    @objc private func voiceChanged() {
        settings.voice = VoiceChoice.allCases[max(0, voicePopup.indexOfSelectedItem)]
        settings.speed = VoiceSpeed.allCases[max(0, speedPopup.indexOfSelectedItem)]
        settings.voiceMode = VoiceMode.allCases[max(0, modePopup.indexOfSelectedItem)]
        settings.speechVolume = volumeSlider.doubleValue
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

    @objc private func openMCP() {
        guard let mcp else { return }
        NSWorkspace.shared.open(mcp.ensureConfigFile())
        mcpLabel.stringValue = "Dosyayı kaydettikten sonra “Yeniden Bağlan”a bas. Silme, gönderme, ödeme ve komut araçları sunulmaz; her çağrı onay ister."
    }

    @objc private func reloadMCP() {
        guard let mcp else { return }
        Task { await mcp.reload() }
    }

    @objc private func openKeys() { NSWorkspace.shared.open(URL(string: "https://platform.claude.com/settings/keys")!) }
    @objc private func openBilling() { NSWorkspace.shared.open(URL(string: "https://platform.claude.com/settings/billing")!) }
}

/// Top-down coordinates so the settings start at the top of the scroll view.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
