import AppKit
import AtlasCore

/// Name + Claude key, with a live connection check.
@MainActor
final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    var onChange: (() -> Void)?
    var onConnected: (() -> Void)?
    var onTestVoice: (() -> Void)?
    var onVoiceInstalled: (() -> Void)?
    var onListenChanged: (() -> Void)?

    var onOpenMemory: (() -> Void)?
    var onOpenDictionary: (() -> Void)?
    var onCheckUpdates: (() -> Void)?
    var onAppearanceChanged: (() -> Void)?
    var healthText: (() -> String)?
    var updateStatus: (() -> String)?
    var preferences: Preferences?
    weak var voice: VoiceController?

    private let sidebar = NSTableView()
    private var pages: [SettingsCategory: NSView] = [:]
    private let secondsPopup = NSPopUpButton()
    private static let secondChoices = [4, 8, 15, 30, 60]
    private let orbCheckbox = NSButton(checkboxWithTitle: "Yüzen ATLAS küresini göster", target: nil, action: nil)
    private let onlyMeCheckbox = NSButton(checkboxWithTitle: "Yalnızca benim sesime yanıt ver", target: nil, action: nil)
    private let guestCheckbox = NSButton(checkboxWithTitle: "Misafir modu (herkesi dinle)", target: nil, action: nil)
    private let speakerInstallButton = NSButton(title: "Ses Profilini Kur (29 MB)", target: nil, action: nil)
    private let enrollButton = NSButton(title: "Sesimi Tanıt", target: nil, action: nil)
    private let deleteVoiceButton = NSButton(title: "Profili Sil", target: nil, action: nil)
    private let speakerLabel = NSTextField(wrappingLabelWithString: "")
    private let speakerRunner = ScriptRunner()
    private let musicCheckbox = NSButton(checkboxWithTitle: "Son 16 parçayı öneriler ve sanatçı seçimi için hatırla", target: nil, action: nil)
    private let airDeckCheckbox = NSButton(checkboxWithTitle: "AirDeck'i aç (kamerayı kullanır)", target: nil, action: nil)
    private let airDeckLabel = NSTextField(wrappingLabelWithString: "Durum: kapalı")
    private let pacePopup = NSPopUpButton()
    private let gesturePopup = NSPopUpButton()
    private let gestureLabel = NSTextField(wrappingLabelWithString: "")
    private var gestureTargets: [String] = []
    var airDeck: AirDeckController?
    var routineNames: (() -> [String])?
    private var slotPopups: [AirDeckSlot: NSPopUpButton] = [:]
    private let eventPopup = NSPopUpButton()
    private let quietCheckbox = NSButton(checkboxWithTitle: "23.00–08.00 arasında yalnızca yazıyla hatırlat", target: nil, action: nil)
    private let cloudField = NSSecureTextField()
    private let cloudLabel = NSTextField(wrappingLabelWithString: "")
    var speaker: PiperSpeaker?
    private let githubField = NSSecureTextField()
    private let githubLabel = NSTextField(wrappingLabelWithString: "")
    private let buildsCheckbox = NSButton(checkboxWithTitle: "Ana daldaki bir derleme bozulursa haber ver", target: nil, action: nil)
    var projects: ProjectCenter? { didSet { githubLabel.stringValue = ProjectCenter.keyStore.read() == nil ? "Anahtar yok: yalnızca herkese açık depolar okunur." : "Anahtar kayıtlı ✓" } }
    var onEventReminder: (() -> Void)?
    private let permissionLabel = NSTextField(wrappingLabelWithString: "")
    private let healthLabel = NSTextField(wrappingLabelWithString: "")
    private let updateLabel = NSTextField(wrappingLabelWithString: "")
    private let settings: Settings
    private let nameField = NSTextField()
    private let keyField = NSSecureTextField()
    private let keyState = NSTextField(labelWithString: "")
    private let result = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Kaydet ve Dene", target: nil, action: nil)
    private let voicePopup = NSPopUpButton()
    private let speedPopup = NSPopUpButton()
    private let modePopup = NSPopUpButton()
    private let tonePopup = NSPopUpButton()
    private let volumeSlider = NSSlider(value: 1, minValue: 0.2, maxValue: 1, target: nil, action: nil)
    private let installButton = NSButton(title: "Sesi Kur", target: nil, action: nil)
    private let installLabel = NSTextField(wrappingLabelWithString: "")
    private var installer: Process?
    private var lastInstallLine = ""
    private let listenModelPopup = NSPopUpButton()
    private let launchCheckbox = NSButton(checkboxWithTitle: "ATLAS açılınca dinlemeye başla", target: nil, action: nil)
    private let briefingCheckbox = NSButton(checkboxWithTitle: "Her sabah ilk açılışta sabah özeti oku", target: nil, action: nil)
    private let pauseCheckbox = NSButton(checkboxWithTitle: "Ben konuşunca ATLAS hemen sussun", target: nil, action: nil)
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
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 540),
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

        voicePopup.addItems(withTitles: VoiceChoice.allCases.map(\.displayName) + [CloudVoice.title])
        voicePopup.target = self
        voicePopup.action = #selector(voiceChanged)
        speedPopup.addItems(withTitles: VoiceSpeed.allCases.map(\.displayName))
        speedPopup.target = self
        speedPopup.action = #selector(voiceChanged)
        tonePopup.addItems(withTitles: VoiceTone.allCases.map(\.displayName))
        tonePopup.target = self
        tonePopup.action = #selector(voiceChanged)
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

        let voiceRow = NSStackView(views: [NSTextField(labelWithString: "Ses:"), voicePopup, NSTextField(labelWithString: "Hız:"), speedPopup, NSTextField(labelWithString: "Tonlama:"), tonePopup])
        voiceRow.spacing = 8
        let modeRow = NSStackView(views: [NSTextField(labelWithString: "Konuşma modu:"), modePopup])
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

        pacePopup.addItems(withTitles: Settings.deckPaces.map(\.title))
        eventPopup.addItems(withTitles: Settings.eventLeadChoices.map { $0 == 0 ? "Kapalı" : "\($0) dakika önce" })
        secondsPopup.addItems(withTitles: Self.secondChoices.map { "\($0) saniye" })
        for control in [secondsPopup, onlyMeCheckbox, guestCheckbox, orbCheckbox, musicCheckbox, airDeckCheckbox, eventPopup, quietCheckbox, buildsCheckbox, gesturePopup, pacePopup, pauseCheckbox] as [NSControl] {
            control.target = self
            control.action = #selector(extrasChanged)
        }
        speakerInstallButton.target = self
        speakerInstallButton.action = #selector(installSpeaker)
        enrollButton.target = self
        enrollButton.action = #selector(enroll)
        deleteVoiceButton.target = self
        deleteVoiceButton.action = #selector(deleteVoice)
        for b in [speakerInstallButton, enrollButton, deleteVoiceButton] { b.bezelStyle = .rounded }
        speakerRunner.onLine = { [weak self] line in self?.speakerLabel.stringValue = line }
        speakerRunner.onFinish = { [weak self] ok, last in
            guard let self else { return }
            self.speakerInstallButton.isEnabled = true
            self.refreshSpeaker()
            if ok { self.onListenChanged?() } else { self.speakerLabel.stringValue = "Kurulum tamamlanamadı. Son mesaj: \(last)" }
        }
        cloudField.placeholderString = "AIza…"
        githubField.placeholderString = "github_pat_…"
        for small in [cloudLabel, githubLabel, gestureLabel, airDeckLabel, speakerLabel, permissionLabel, updateLabel] {
            small.font = .systemFont(ofSize: 12)
            small.textColor = .secondaryLabelColor
        }
        healthLabel.font = .systemFont(ofSize: 12)
        healthLabel.isSelectable = true

        let secondsRow = row([NSTextField(labelWithString: "Cevaptan sonra dinlemeye devam:"), secondsPopup])
        let speakerButtons = row([speakerInstallButton, enrollButton, deleteVoiceButton])
        let permissionButtons = HealthReport.permissions().map { item in
            let b = button(item.name + " ayarını aç", #selector(openPermission(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(item.pane)
            return b
        }

        let slotRows: [NSView] = AirDeckSlot.allCases.map { slot in
            let popup = NSPopUpButton()
            popup.addItems(withTitles: AirDeckAction.allCases.map(\.title))
            popup.target = self
            popup.action = #selector(extrasChanged)
            slotPopups[slot] = popup
            let name = NSTextField(labelWithString: slot.title + ":")
            name.widthAnchor.constraint(equalToConstant: 60).isActive = true
            return row([name, popup])
        }

        let content2: [SettingsCategory: [NSView]] = [
            .general: [label("Adın"), nameField, label("Claude anahtarı"), keyField, keyState, actions, links, result,
                       label("Görünüm ve açılış"), orbCheckbox, note("Küreye bir kez tıklayınca konuşma başlar, çift tıklayınca sohbet açılır. Sürükleyerek taşıyabilirsin; tam ekran uygulamalarda görünmez."),
                       launchCheckbox, briefingCheckbox,
                       label("Takvim hatırlatması"), row([NSTextField(labelWithString: "Etkinlikten önce haber ver:"), eventPopup]), quietCheckbox,
                       note("Alarmlar ve zamanlayıcılar gece de çalar. Mac uykudaysa hiçbiri çalmaz.")],
            .voice: [label("Ses"), voiceRow, voiceButtons, installLabel, label("Ses düzeyi"), volumeSlider,
                     label("Google sesi: Achird (isteğe bağlı)"), cloudField,
                     row([button("Anahtarı Kaydet", #selector(saveCloud)), button("Kaldır", #selector(removeCloud)), button("1. Hizmeti aç", #selector(openCloudService)), button("2. Anahtar oluştur", #selector(openCloudKeys))]), cloudLabel,
                     note("Seçiliyken ATLAS'ın söylediği cümleler sese çevrilmek için Google'a gider; senin ses kaydın gitmez. İnternet yoksa ya da konuşma gizliyse Mac'teki ses konuşur. ATLAS ayda 900 bin karakterde durur, böylece Google'ın ücretsiz bir milyonu aşılmaz. Tonlama ayarı bu seste etkisizdir.")],
            .listening: [label("Dinleme (Whisper)"), listenRow, listenInstallButton, listenLabel, pauseCheckbox, note("Söz değil gürültü olduğu anlaşılırsa kaldığı yerden devam eder. Televizyon ya da başka konuşmalar sürekli susturuyorsa kapat. Müzik çalarken susturmak için “Atlas” ya da “dur” de."), noiseCheckbox, secondsRow,
                         label("Uyandırma"), wakeCheckbox, wakeInstallButton, wakeLabel,
                         label("Ses profili (isteğe bağlı)"), onlyMeCheckbox, guestCheckbox, speakerButtons, speakerLabel],
            .personality: [label("Konuşma biçimi"), modeRow,
                           note("Minimal: yalnızca sonuç. Dengeli: kısa ve doğal. Ayrıntılı: gerekçeli. Sessiz: yalnızca yazı. Gece: kısa ve alçak sesle. Uzun cevabın tamamı her zaman ekrandadır; kalanını duymak için “devamını oku” de.")],
            .memory: [label("Hafıza"), button("Hafıza Merkezini Aç…", #selector(openMemoryCenter)),
                      note("Kayıtları görür, düzenler, siler; hafızayı kapatabilir ya da gizli konuşma başlatabilirsin."),
                      label("Projeler"), button("Projeleri Aç…", #selector(openProjects)),
                      note("“Gridiron'da nerede kalmıştım?”, “Crownless için karar ekle: …”, “Son derleme geçti mi?” diyebilirsin. “Crownless için bir fikrim var” deyip anlat; toparlayıp yazar."),
                      label("GitHub (isteğe bağlı)"), githubField,
                      row([button("Anahtarı Kaydet", #selector(saveGitHub)), button("Kaldır", #selector(removeGitHub)), button("Anahtar oluştur", #selector(openGitHub))]), githubLabel, buildsCheckbox,
                      note("Özel depolar için: sayfada depolarını seç; Repository permissions altında yalnızca Actions ve Contents için “Read-only” ver. ATLAS depoya hiçbir şey yazmaz. Anahtar yalnızca Anahtar Zinciri'nde durur.")],
            .learning: [label("Sözlük ve öğrenme"), button("Sözlüğü Aç…", #selector(openDictionaryCenter)),
                        note("Bir düzeltme iki kez görülmeden kural olmaz. Yanlış öğrenilen satırı silmen yeterli.")],
            .media: [label("Müzik"), musicCheckbox,
                     note("Aynı adlı şarkıyı birkaç kişi söylüyorsa ATLAS önce dinlediğin sanatçılara, sözlüğündeki sanatçılara ve Müzik kütüphanene bakar; emin olamazsa sorar."),
                     label("Video"), note("Açık YouTube videosunda: “30 saniye ileri sar”, “hızı 1.5 yap”, “sesi kapat”, “sonraki videoya geç”, “videoyu baştan başlat”."),
                     label("AirDeck: el hareketleri"), airDeckCheckbox, airDeckLabel,
                     note("Açık avucunu kameraya bir saniyeye yakın sabit tut: dairesel panel açılır. Elini bir yöne götür ve yumruk yap: o yöndeki işlem çalışır. Seste yumruğu tutarsan devam eder. Şarkı seçmek için 👌 işaretini yarım saniye göster: playlist'lerin açılır. Listede ☝️ yukarı, ✌️ aşağı götürür: kısa gösterince bir satır, tutunca devam eder. Yumruk ya da sağa savurmak seçer, yeniden 👌 ya da sola savurmak geri döner. ATLAS konuşurken açık avuç onu susturur. Görüntü Mac'ten çıkmaz ve kaydedilmez. Kamera yalnızca bu kutu işaretliyken açıktır.")] + slotRows + [
                     row([NSTextField(labelWithString: "Listenin kayma hızı:"), pacePopup]),
                     label("AirDeck: kendi hareketin"), row([button("Hareketi Öğret", #selector(teachGesture)), button("Unut", #selector(forgetGesture)), gesturePopup]), gestureLabel,
                     note("Örneğin 👍 ya da 🤙. Yalnızca parmak noktalarının konumu saklanır, görüntü saklanmaz. Hiçbir onay penceresini onaylayamaz."),
                     label("AirDeck: sunum"), note("“Sunum modunu aç” de ya da menüden seç. Açık elini sağa savur: sonraki slayt, sola savur: önceki. Panel ekrana gelmez. Keynote ve PowerPoint'te çalışır.")],
            .privacy: [label("Mac'inden ne çıkar?"),
                       note("Ses kaydın çıkmaz: tanıma bu Mac'te yapılır. Google sesini seçersen ATLAS'ın söylediği cümleler Google'a gider; seçmezsen konuşma da Mac'te yapılır. Yazıya dönen isteğin ve ilgili hafıza kayıtları cevap için Claude'a gider. Şarkı adı Apple kataloğunda aranır. Radyo adı radio-browser.info rehberinde aranır, yayın radyonun kendi sunucusundan gelir. “Bunu özetle” gibi bir komut verirsen kopyaladığın metin, bir fikir anlatırsan anlattığın Claude'a gider; pano başka zaman okunmaz. Proje takibi GitHub'dan yalnızca okur. Ekran görüntüsü yalnızca onaylarsan gönderilir."),
                       label("Ses profili"), note("Yalnızca bu Mac'te sayısal bir parmak izi olarak durur, kayıt saklanmaz. Hiçbir işlemi tek başına onaylamaz."),
                       label("Teşhis"), note("Sağlık bilgisi konuşma metni içermez.")],
            .permissions: [label("macOS izinleri"), permissionLabel] + permissionButtons,
            .performance: [label("Sağlık ve performans"), button("Yenile", #selector(refreshHealth)), healthLabel],
            .updates: [label("Güncellemeler"), updateLabel, button("Şimdi Denetle", #selector(checkUpdates))],
            .developer: [label("Uygulama bağlantıları (MCP, deneysel)"), mcpButtons, mcpLabel,
                         label("Teşhis"), button("Sağlık Raporunu Kopyala", #selector(copyHealth))],
        ]

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("category"))
        column.width = 140
        sidebar.addTableColumn(column)
        sidebar.headerView = nil
        sidebar.style = .sourceList
        sidebar.rowHeight = 28
        sidebar.dataSource = self
        sidebar.delegate = self
        sidebar.allowsEmptySelection = false
        let list = NSScrollView()
        list.documentView = sidebar
        list.drawsBackground = false
        list.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: content.topAnchor),
            list.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            list.widthAnchor.constraint(equalToConstant: 160),
        ])
        for category in SettingsCategory.allCases {
            let page = makePage(content2[category] ?? [])
            page.isHidden = true
            content.addSubview(page)
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: content.topAnchor),
                page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                page.leadingAnchor.constraint(equalTo: list.trailingAnchor),
                page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            ])
            pages[category] = page
        }
        sidebar.reloadData()
        select(.general)
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.spacing = 8
        return stack
    }

    private func note(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        return field
    }

    /// One scrolling page. Text fields take the full width; a bold title starts a new group.
    private func makePage(_ views: [NSView]) -> NSScrollView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (i, view) in views.enumerated() {
            guard let field = view as? NSTextField else {
                if view === volumeSlider { view.widthAnchor.constraint(equalToConstant: 220).isActive = true }
                continue
            }
            let title = field.font == .boldSystemFont(ofSize: 12)
            if title, i > 0 { stack.setCustomSpacing(20, after: views[i - 1]) }
            if !title { field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -20),
        ])
        return scroll
    }

    func numberOfRows(in tableView: NSTableView) -> Int { SettingsCategory.allCases.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let text = NSTextField(labelWithString: SettingsCategory.allCases[row].title)
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        NSLayoutConstraint.activate([
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard SettingsCategory.allCases.indices.contains(sidebar.selectedRow) else { return }
        let chosen = SettingsCategory.allCases[sidebar.selectedRow]
        for (category, page) in pages { page.isHidden = category != chosen }
        if chosen == .performance { refreshHealth() }
        if chosen == .permissions { refreshPermissions() }
    }

    func select(_ category: SettingsCategory) {
        sidebar.selectRowIndexes(IndexSet(integer: category.rawValue), byExtendingSelection: false)
        tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification))
    }

    private func refreshPermissions() {
        permissionLabel.stringValue = HealthReport.permissions().map { $0.name + ": " + $0.state }.joined(separator: "\n")
    }

    @objc private func refreshHealth() { healthLabel.stringValue = healthText?() ?? "" }

    @objc private func copyHealth() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(healthText?() ?? "", forType: .string)
    }

    @objc private func openPermission(_ sender: NSButton) {
        guard let pane = sender.identifier?.rawValue,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openMemoryCenter() { onOpenMemory?() }
    @objc private func openDictionaryCenter() { onOpenDictionary?() }

    @objc private func checkUpdates() { onCheckUpdates?() }

    @objc private func extrasChanged(_ sender: NSControl) {
        if sender === onlyMeCheckbox, onlyMeCheckbox.state == .on, voice?.voiceProfile.exists != true {
            onlyMeCheckbox.state = .off
            speakerLabel.stringValue = "Önce sesini tanıtman gerekiyor."
            return
        }
        settings.floatingOrb = orbCheckbox.state == .on
        settings.onlyMyVoice = onlyMeCheckbox.state == .on
        settings.guestMode = guestCheckbox.state == .on
        preferences?.learnMusic = musicCheckbox.state == .on
        let lead = Settings.eventLeadChoices[max(0, eventPopup.indexOfSelectedItem)]
        settings.quietNights = quietCheckbox.state == .on
        if lead != settings.eventLeadMinutes {
            settings.eventLeadMinutes = lead
            onEventReminder?()
        }
        if gestureTargets.indices.contains(gesturePopup.indexOfSelectedItem) { settings.handTarget = gestureTargets[gesturePopup.indexOfSelectedItem] }
        settings.deckPace = max(0, pacePopup.indexOfSelectedItem)
        settings.instantPause = pauseCheckbox.state == .on
        settings.watchBuilds = buildsCheckbox.state == .on
        settings.airDeck = airDeckCheckbox.state == .on
        for (slot, popup) in slotPopups { settings.setAirDeckAction(AirDeckAction.allCases[max(0, popup.indexOfSelectedItem)], for: slot) }
        onAppearanceChanged?()
        if sender === secondsPopup {
            settings.conversationSeconds = Self.secondChoices[max(0, secondsPopup.indexOfSelectedItem)]
            onListenChanged?()
        }
    }

    func showAirDeck(_ status: String) { airDeckLabel.stringValue = "Durum: " + status }

    private func refreshSpeaker() {
        guard !speakerRunner.isRunning else { return }
        let installed = PiperPaths(base: VoiceController.piperBase).isSpeakerModelInstalled(fileExists: FileManager.default.fileExists(atPath:))
        let exists = voice?.voiceProfile.exists ?? false
        speakerInstallButton.isHidden = installed
        enrollButton.isHidden = !installed
        enrollButton.title = exists ? "Sesimi Yeniden Tanıt" : "Sesimi Tanıt"
        deleteVoiceButton.isHidden = !exists
        speakerLabel.stringValue = !installed
            ? "Televizyondaki ya da başka birinin sesini senden ayırmaya yardım eder. Küçük bir model (29 MB) iner, her şey bu Mac'te kalır. Zorunlu değildir."
            : (exists ? "Ses profilin var ✓ Emin olamadığında ATLAS seni dinlemeye devam eder. Bu bir kilit değildir, onay gereken işlemler yine onay ister."
                      : "Model kurulu. “Sesimi Tanıt” ile altı kısa cümle söyle; kayıtlar saklanmaz.")
    }

    @objc private func installSpeaker() {
        guard let script = Bundle.main.url(forResource: "setup-speaker", withExtension: "sh"),
              speakerRunner.run(script: script, arguments: [VoiceController.piperBase.path]) else {
            speakerLabel.stringValue = "Kurulum başlatılamadı."
            return
        }
        speakerInstallButton.isEnabled = false
        speakerLabel.stringValue = "Kurulum başladı…"
    }

    @objc private func enroll() {
        guard let voice else { return }
        enrollButton.isEnabled = false
        Task { @MainActor in
            let message = await voice.enroll { [weak self] text in self?.speakerLabel.stringValue = text }
            self.enrollButton.isEnabled = true
            self.refreshSpeaker()
            self.speakerLabel.stringValue = message
        }
    }

    @objc private func deleteVoice() {
        voice?.voiceProfile.delete()
        settings.onlyMyVoice = false
        onlyMeCheckbox.state = .off
        refreshSpeaker()
        speakerLabel.stringValue = "Ses profilin silindi."
    }

    func refresh() {
        nameField.stringValue = settings.userName ?? ""
        keyField.stringValue = ""
        keyState.stringValue = settings.hasKey ? "Kayıtlı ✓ (değiştirmek için yenisini yapıştır)" : "Henüz anahtar yok"
        result.stringValue = ""
        refreshCloud()
        speedPopup.selectItem(at: VoiceSpeed.allCases.firstIndex(of: settings.speed) ?? 1)
        tonePopup.selectItem(at: VoiceTone.allCases.firstIndex(of: settings.tone) ?? 0)
        modePopup.selectItem(at: VoiceMode.allCases.firstIndex(of: settings.voiceMode) ?? 0)
        volumeSlider.doubleValue = settings.speechVolume
        listenModelPopup.selectItem(at: WhisperModel.allCases.firstIndex(of: settings.whisperModel) ?? 0)
        launchCheckbox.state = settings.listenOnLaunch ? .on : .off
        pauseCheckbox.state = settings.instantPause ? .on : .off
        noiseCheckbox.state = settings.noiseReduction ? .on : .off
        briefingCheckbox.state = settings.morningBriefing ? .on : .off
        wakeCheckbox.state = settings.heyAtlasModel ? .on : .off
        eventPopup.selectItem(at: Settings.eventLeadChoices.firstIndex(of: settings.eventLeadMinutes) ?? 2)
        let actions = AirDeckAction.allCases.filter { $0 != .nothing }, routines = routineNames?() ?? []
        gestureTargets = actions.map(\.rawValue) + routines.map { "rutin:" + $0 }
        gesturePopup.removeAllItems()
        gesturePopup.addItems(withTitles: actions.map(\.title) + routines.map { "Rutin: " + $0 })
        gesturePopup.selectItem(at: gestureTargets.firstIndex(of: settings.handTarget) ?? 0)
        gestureLabel.stringValue = settings.handTemplate == nil ? "Henüz hareket öğretilmedi." : "Bir hareket kayıtlı ✓"
        pacePopup.selectItem(at: settings.deckPace)
        buildsCheckbox.state = settings.watchBuilds ? .on : .off
        quietCheckbox.state = settings.quietNights ? .on : .off
        orbCheckbox.state = settings.floatingOrb ? .on : .off
        airDeckCheckbox.state = settings.airDeck ? .on : .off
        for (slot, popup) in slotPopups { popup.selectItem(at: AirDeckAction.allCases.firstIndex(of: settings.airDeckAction(slot)) ?? 0) }
        onlyMeCheckbox.state = settings.onlyMyVoice ? .on : .off
        guestCheckbox.state = settings.guestMode ? .on : .off
        musicCheckbox.state = preferences?.learnMusic == true ? .on : .off
        let seconds = settings.conversationSeconds
        secondsPopup.selectItem(at: Self.secondChoices.indices.min { abs(Self.secondChoices[$0] - seconds) < abs(Self.secondChoices[$1] - seconds) } ?? 1)
        updateLabel.stringValue = "Kurulu sürüm: \(AtlasInfo.version). Durum: \(updateStatus?() ?? ""). ATLAS açılışta ve altı saatte bir kendisi denetler."
        if voice?.enrolling != true { refreshSpeaker() }
        refreshPermissions()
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

    @objc private func teachGesture() {
        guard let airDeck, airDeck.isRunning else { gestureLabel.stringValue = "Önce AirDeck'i aç."; return }
        Task { @MainActor in
            let answer = await airDeck.teach { self.gestureLabel.stringValue = $0 }
            self.gestureLabel.stringValue = answer
        }
    }

    @objc private func forgetGesture() {
        airDeck?.forgetGesture()
        gestureLabel.stringValue = "Hareket silindi."
    }

    private func refreshCloud() {
        voicePopup.selectItem(at: settings.cloudVoice ? VoiceChoice.allCases.count : VoiceChoice.allCases.firstIndex(of: settings.voice) ?? 0)
        cloudLabel.stringValue = speaker?.hasCloudKey == true ? "Anahtar kayıtlı ✓ " + (speaker?.meter.summary ?? "") : "Anahtar yok."
    }

    @objc private func openCloudService() { NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/library/texttospeech.googleapis.com")!) }
    @objc private func openCloudKeys() { NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/credentials")!) }

    @objc private func saveCloud() {
        let typed = cloudField.stringValue
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let speaker else { return }
        cloudLabel.stringValue = "Deniyorum…"
        Task { @MainActor in
            let problem = await speaker.saveCloudKey(typed)
            self.cloudField.stringValue = ""
            self.refreshCloud()
            if let problem { self.cloudLabel.stringValue = problem } else { self.onTestVoice?() }
        }
    }

    @objc private func removeCloud() {
        speaker?.removeCloudKey()
        refreshCloud()
    }

    @objc private func openProjects() { projects?.edit() }
    @objc private func openGitHub() { NSWorkspace.shared.open(URL(string: "https://github.com/settings/personal-access-tokens/new")!) }

    @objc private func saveGitHub() {
        let typed = githubField.stringValue
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let projects else { return }
        githubLabel.stringValue = "Denetliyorum…"
        Task { @MainActor in
            let problem = await projects.saveKey(typed)
            self.githubField.stringValue = ""
            self.githubLabel.stringValue = problem ?? "Anahtar kayıtlı ✓"
        }
    }

    @objc private func removeGitHub() {
        projects?.removeKey()
        githubLabel.stringValue = "Anahtar silindi."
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
        let choice = max(0, voicePopup.indexOfSelectedItem)
        if VoiceChoice.allCases.indices.contains(choice) {
            settings.voice = VoiceChoice.allCases[choice]
            settings.cloudVoice = false
        } else if speaker?.hasCloudKey == true {
            settings.cloudVoice = true
        } else {
            refreshCloud()
            cloudLabel.stringValue = "Bu ses için önce aşağıdaki iki adımı yapıp anahtarı kaydet."
        }
        settings.speed = VoiceSpeed.allCases[max(0, speedPopup.indexOfSelectedItem)]
        settings.tone = VoiceTone.allCases[max(0, tonePopup.indexOfSelectedItem)]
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
