import AppKit
import AtlasCore

/// The memory window: every record is one line, "[Kategori] içerik". The user can search, filter, edit, delete and switch memory off.
@MainActor
final class MemoryCenter: NSObject, NSSearchFieldDelegate {
    private let store: MemoryStore
    private let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 190))
    private let search = NSSearchField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    private let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 24), pullsDown: false)
    private var full: String

    init(store: MemoryStore, addition: String?) {
        self.store = store
        var lines = store.exportText()
        if let addition, !addition.isEmpty {
            lines += (lines.isEmpty ? "" : "\n") + "[" + MemoryClassifier.category(for: addition).title + "] " + addition
        }
        full = lines
        super.init()
        textView.isRichText = false
        textView.string = lines
        search.placeholderString = "Ara"
        search.delegate = self
        popup.addItems(withTitles: ["Tüm kategoriler"] + MemoryCategory.allCases.map(\.title))
        popup.target = self
        popup.action = #selector(refresh)
    }

    private var filtering: Bool { popup.indexOfSelectedItem > 0 || !search.stringValue.trimmingCharacters(in: .whitespaces).isEmpty }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    @objc func refresh() {
        if textView.isEditable { full = textView.string }
        guard filtering else {
            textView.isEditable = true
            textView.string = full
            return
        }
        let prefix = popup.indexOfSelectedItem > 0 ? "[" + MemoryCategory.allCases[popup.indexOfSelectedItem - 1].title + "]" : nil
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        let shown = full.components(separatedBy: "\n").filter { line in
            (prefix.map { line.hasPrefix($0) } ?? true) && (query.isEmpty || line.localizedCaseInsensitiveContains(query))
        }
        textView.isEditable = false
        textView.string = shown.joined(separator: "\n")
    }

    func run(conversation: Conversation?, preferences: Preferences, approveClear: () -> Bool) -> ToolOutcome {
        let alert = NSAlert()
        alert.messageText = "Hafıza Merkezi"
        alert.informativeText = "Her satır bir kayıttır: [Kategori] içerik. Satırı düzenleyebilir, silebilir ya da yeni satır ekleyebilirsin. Claude'a yalnızca isteğinle ilgili kayıtlar gider. Kart, kimlik numarası ve parola kaydedilmez. Arama veya kategori seçiliyken düzenleme kapalıdır."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 190))
        scroll.hasVerticalScroller = true
        scroll.documentView = textView
        let memoryOn = NSButton(checkboxWithTitle: "Hafızayı kullan (kapalıyken kayıt gönderilmez)", target: nil, action: nil)
        memoryOn.state = preferences.memoryEnabled ? .on : .off
        let privateOn = NSButton(checkboxWithTitle: "Gizli konuşma: bu oturumda hafızaya yazma ve okuma", target: nil, action: nil)
        privateOn.state = (conversation?.privateMode ?? false) ? .on : .off
        let music = NSButton(checkboxWithTitle: "Son 16 parçayı öneriler için paylaş (kapatınca silinir)", target: nil, action: nil)
        music.state = preferences.learnMusic ? .on : .off
        let stack = NSStackView(views: [popup, search, scroll, memoryOn, privateOn, music])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.frame = NSRect(x: 0, y: 0, width: 470, height: 330)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Vazgeç")
        alert.addButton(withTitle: "Kaydet")
        alert.addButton(withTitle: "Tümünü sil")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            let text = textView.isEditable ? textView.string : full
            guard !text.contains("sk-ant-") else { return .error("Hafıza kaydedilemedi: anahtar içeriyor.") }
            let count = store.importText(text)
            preferences.memoryEnabled = memoryOn.state == .on
            preferences.learnMusic = music.state == .on
            conversation?.memoryEnabled = preferences.memoryEnabled
            conversation?.privateMode = privateOn.state == .on
            return .ok("Hafıza güncellendi: \(count) kayıt.")
        case .alertThirdButtonReturn:
            guard approveClear() else { return .error("İşlem iptal edildi.") }
            store.clear()
            preferences.learnMusic = false
            return .ok("Hafıza silindi. Açık konuşmayı temizlemek için Yeni Sohbet’i kullan.")
        default: return .error("İşlem iptal edildi.")
        }
    }
}
