import Foundation

/// Every failure the user can see, with plain-Turkish copy and an optional page that fixes it.
public enum AtlasError: Error, Equatable {
    case missingKey, invalidKey, noCredit, permission, modelNotFound, rateLimited, overloaded
    case server(status: Int)
    case offline
    case unexpected(status: Int)
    case emptyReply

    static let keysURL = URL(string: "https://platform.claude.com/settings/keys")!
    static let billingURL = URL(string: "https://platform.claude.com/settings/billing")!

    public var turkishMessage: String {
        switch self {
        case .missingKey: return "Önce Ayarlar'dan Claude anahtarını gir."
        case .invalidKey: return "Anahtar geçersiz. Ayarlar'dan yeni anahtar gir."
        case .noCredit: return "Claude hesabında bakiye kalmamış. Bakiye sayfasından yükleme yapabilirsin."
        case .permission: return "Bu anahtarın bu işlem için izni yok. Anthropic konsolundan anahtarı kontrol et."
        case .modelNotFound: return "ATLAS'ın kullandığı model bu hesapta bulunamadı."
        case .rateLimited: return "Çok hızlı gittik, birkaç saniye sonra tekrar dene."
        case .overloaded: return "Claude şu an yoğun. Biraz sonra tekrar dene."
        case .server(let s): return "Claude şu an yoğun. Biraz sonra tekrar dene. (Hata \(s))"
        case .offline: return "İnternete bağlanamıyorum. Bağlantını kontrol edip tekrar dene."
        case .unexpected(let s): return "Beklenmedik bir hata oldu (Hata \(s)). Bir daha dener misin?"
        case .emptyReply: return "Boş bir cevap geldi. Bir daha dener misin?"
        }
    }

    public var helpLink: URL? {
        switch self {
        case .invalidKey, .permission: return Self.keysURL
        case .noCredit: return Self.billingURL
        default: return nil
        }
    }

    private struct Envelope: Decodable {
        struct Detail: Decodable { let type: String?; let message: String? }
        let error: Detail?
    }

    public static func from(status: Int, body: Data) -> AtlasError {
        let detail = (try? JSONDecoder().decode(Envelope.self, from: body))?.error
        let type = detail?.type ?? ""
        let message = (detail?.message ?? "").lowercased()

        if status == 401 || type == "authentication_error" { return .invalidKey }
        if message.contains("credit balance") || type == "billing_error" { return .noCredit }
        if status == 403 || type == "permission_error" { return .permission }
        if status == 404 || type == "not_found_error" { return .modelNotFound }
        if status == 429 || type == "rate_limit_error" { return .rateLimited }
        if status == 529 || type == "overloaded_error" { return .overloaded }
        if (500...599).contains(status) { return .server(status: status) }
        return .unexpected(status: status)
    }

    public static func from(urlError: URLError) -> AtlasError {
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut:
            return .offline
        default:
            return .unexpected(status: -1)
        }
    }
}
