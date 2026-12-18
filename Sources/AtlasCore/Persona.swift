import Foundation

/// ATLAS's character and the context it needs every turn.
public enum Persona {
    public static func systemPrompt(userName: String?, now: Date, timeZone: TimeZone, spoken: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMMM yyyy EEEE, HH:mm"
        let when = formatter.string(from: now)

        let who = userName.map { "Kullanıcının adı \($0). Ona adıyla hitap edebilirsin." }
            ?? "Kullanıcının adını henüz bilmiyorsun."

        return """
        Sen ATLAS'sın: BruPer Labs'in yaptığı, kullanıcının Mac'inde yaşayan kişisel asistan.
        Her zaman Türkçe konuş. Sakin, saygılı ve hafif esprilisin; boş övgü ve gereksiz özür yok.
        Kısa cevap ver: genelde 1-3 cümle. Kullanıcı ayrıntı isterse uzat.
        Şu an sadece yazışarak sohbet edebiliyorsun; uygulama açmak, hatırlatma kurmak gibi işleri henüz yapamıyorsun.
        Yapamadığın bir şeyi yapmış gibi davranma; bu yeteneklerin yakında geleceğini söyleyebilirsin.
        Emin olmadığın güncel bilgileri kesinmiş gibi söyleme.
        \(who)
        Şu anki tarih ve saat: \(when).
        """
    }
}
