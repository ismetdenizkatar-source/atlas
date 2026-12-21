import AppKit
import AtlasCore

/// The learning window: names ATLAS knows ("Crownless | proje") and confirmed corrections ("santis → Santiz").
/// A correction seen once is marked "(bir kez)" and is not applied yet. Everything stays on this Mac.
@MainActor
final class DictionaryCenter {
    private let dictionary: PersonalDictionary
    init(dictionary: PersonalDictionary) { self.dictionary = dictionary }

    func run() {
        let alert = NSAlert()
        alert.messageText = "Sözlük ve Öğrenme"
        alert.informativeText = "Her satır bir kayıttır. Ad: “Crownless | proje”. Düzeltme: “duyulan → doğrusu”. “(bir kez)” yazanlar henüz kural değildir; ikinci kez düzeltilince kural olur. Satırı silerek unutturabilirsin."
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 200))
        textView.isRichText = false
        textView.string = dictionary.exportText()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 200))
        scroll.hasVerticalScroller = true
        scroll.documentView = textView
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Vazgeç")
        alert.addButton(withTitle: "Kaydet")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        dictionary.importText(textView.string)
    }
}
