import Foundation

/// What ATLAS says about music and video. These texts are read aloud as they are,
/// so they must sound like speech: what happened and what the user can do next.
public enum MusicReply {
    public static let nothingToPlay =
        "Kütüphanende çalacak bir şey bulamadım. Ne dinlemek istersin? Bir şarkı ya da sanatçı söyle, Apple Music'te arayayım."

    public static func catalogUncertain(_ query: String, searchOpened: Bool) -> String {
        searchOpened
            ? "“\(query)” için Apple Music'te kesin bir eşleşme bulamadım. Müzik'te aramayı açtım, oradan seçebilirsin. İstersen YouTube'da açayım."
            : "Müzik uygulamasını açamadım. İstersen “\(query)” şarkısını YouTube'da açayım."
    }

    public static func openedNotConfirmed(artist: String, title: String) -> String {
        "Apple Music'te \(artist) – \(title) şarkısını açtım. Çalmaya başlamadıysa Müzik'te oynat düğmesine basman yeterli."
    }

    public static let searchShownNotConfirmed =
        "Müzik'te aramayı açtım ve şarkı listede görünüyor. Çalmaya başlamadıysa ilk sonuca tıklaman yeterli."

    public static let notInCatalog = "Bu şarkıyı Apple Music'te bulamadım."

    public static let youtubeNeedsJavaScript =
        "YouTube'u açtım ama videoyu kendim başlatamadım. Brave'de Görünüm → Geliştirici → “Apple Events'ten JavaScript'e İzin Ver” seçeneğini açarsan bir dahakine ben başlatırım. Şimdilik ilk videoya tıklaman yeterli."

    public static let videoDidNotStart =
        "Videoyu başlatamadım, Brave otomatik oynatmayı engelliyor olabilir. Videoya bir kez tıklaman yeterli."
}
