import Foundation

extension SongOption {
    private static func sharedTitle(_ songs: [SongOption]) -> String? {
        guard let first = songs.first,
              songs.allSatisfy({ SongMatcher.key($0.title) == SongMatcher.key(first.title) }) else { return nil }
        return first.title
    }

    public static func question(_ songs: [SongOption]) -> String {
        if songs.count == 1, let only = songs.first { return "\(only.artist) – \(only.title) parçasını mı çalayım?" }
        if let title = sharedTitle(songs) {
            if songs.count > 3 { return "“\(title)” için hangi sanatçıyı istiyorsun?" }
            return "“\(title)” için hangisini çalayım? " + songs.map(\.artist).joined(separator:", ") + "?"
        }
        return "Hangisini çalayım? " + songs.prefix(3).map { $0.artist + " – " + $0.title }.joined(separator:", ") + "?"
    }

    static func followUp(_ input: String, options: [SongOption]) -> String? {
        if let selected = selected(input,from:options) { return selected }
        guard let title = sharedTitle(options) else { return nil }
        var raw = input
        if case .command(let rest) = WakeWord.parse(input) { raw = rest }
        // A new app/volume command must not be sent as an artist search.
        guard WakeWord.fold(raw).range(of:#" (?:aç|açar mısın|açabilir misin)$"#,options:.regularExpression) == nil else { return nil }
        let artist = raw.replacingOccurrences(of:#"(?i)(?:['’](?:den|dan|ten|tan|i|ı|u|ü|yi|yı|yu|yü))?(?:\s+(?:çal|çalar mısın))?[!.…]*$"#,with:"",options:.regularExpression)
        guard let name = M6.shortSongFragment(artist),
              !["ilkini","ikincisi","üçüncüsü","dördüncüsü","başkası","başka","diğeri","hiçbiri"].contains(WakeWord.fold(name)) else { return nil }
        if M6.tracksMatch(title,name) {
            let key = SongMatcher.key(name), wanted = SongMatcher.key(title)
            return key != wanted && (key.hasSuffix(wanted) || key.hasPrefix(wanted)) ? name : nil
        }
        // The requested artist need not be among Apple's first results.
        return M6.cleanSong(name + " " + title)
    }
}

extension M6 {
    static func shortSongFragment(_ input: String) -> String? {
        let s = input.trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:".!…,")))
        let q = WakeWord.fold(s)
        let words = q.split(separator:" ")
        guard !q.isEmpty, words.count <= 5, s.count <= 64, !wantsVideo(s),
              WakeWord.parse(s) == .none, !WakeWord.isEnd(s),
              s.range(of:#"^[\p{L}\p{M}][\p{L}\p{M}\p{N} '&’.-]*$"#,options:.regularExpression) != nil,
              !s.contains(".."), !s.contains(".com"),
              !["boş ver","sağ ol","bir dakika","bir saniye","nasılsın","iyi geceler","bilmiyorum","istemiyorum","tamam","sağol","selam","merhaba","teşekkürler","devam et","bir şey","neyse","anlamadım"].contains(q),
              Set(words).isDisjoint(with:["evet","hayır","yok","iptal","vazgeç","vazgeçtim","kalsın","bekle","dur","durdur","kapat","aç","çal","sus","ses","sesi","hava","saat","mikrofon","mikrofonu","dinleme","izin","açık","teşekkür","atlas","ben","benim","bana","ne","nasıl","neden","niye","kim","nedir","hangi","mı","mi","musun","mısın","anlamadın","arama","telefon","mesaj","not","takvim","şifre","adres","alarm","şarkı","şarkıyı","lütfen","kapatır","durdurur","yap","göster","gönder","anlat","bugün","yarın","dün","tarifi","açar","çalma","uygulama","spotify"])
        else { return nil }
        return s
    }

    // A correction can suggest a question, never authorize playback by itself.
    static func correctedPair(previous: String, correction: String) -> SongOption? {
        guard let phrase = shortSongFragment(previous), let title = shortSongFragment(correction) else { return nil }
        let words = phrase.split(separator:" ")
        guard words.count > 1 else { return nil }
        let key = SongMatcher.key(title)
        for i in words.indices.dropFirst() {
            let before = SongMatcher.key(words[i...].joined())
            guard min(key.count,before.count) >= 5, key.prefix(2) == before.prefix(2),
                  key == before || SongMatcher.close(key,before,correction:true) else { continue }
            return SongOption(title:title,artist:words[..<i].joined(separator:" "))
        }
        return nil
    }

    static func requestsPreviousSong(_ input: String) -> Bool {
        var raw = input
        if case .command(let rest) = WakeWord.parse(raw) { raw = rest }
        return WakeWord.fold(raw).range(of:#"^(?:bana )?(?:(?:o |bu )?(?:şarkıyı|parçayı|şunu|onu|bunu) )?(?:aç|çal|açar mısın|çalar mısın|açabilir misin|çalabilir misin)(?: şarkıyı| parçayı)?(?: lütfen)?$"#,options:.regularExpression) != nil
    }

    static func accessibilityReply(_ text: String, recentMusic: Bool, trusted: Bool?) -> String? {
        let q = WakeWord.fold(text)
        let access = q.contains("erişilebilirlik")
        let permission = q.split(separator:" ").contains { $0.hasPrefix("izin") || $0.hasPrefix("izn") }
        guard let trusted, access || (recentMusic && permission &&
              !["mikrofon","brave","kamera","otomasyon","ekran"].contains(where:q.contains)) else { return nil }
        guard !["ver","kapat","ayarları","ayarlara","göster","ayarla"].contains(where:q.contains) else { return nil }
        if trusted { return "macOS şu an çalışan ATLAS’a Erişilebilirlik izni veriyor. Bu izin tek başına Müzik aramasının sonucunu doğrulamıyor." }
        return "macOS şu an çalışan ATLAS’a Erişilebilirlik erişimi bildirmiyor. Ayarlarda izin açık görünse de bu kopya arama kutusunu denetleyemiyor. Apple katalog araması bu izinden bağımsız çalışıyor."
    }
}

public protocol MusicAccessStatus: AnyObject {
    @MainActor var accessibilityTrusted: Bool { get }
}
