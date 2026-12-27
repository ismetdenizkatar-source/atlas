import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct BuildRun: Equatable {
    public let id: Int
    public let name: String
    public let title: String
    public let branch: String
    public let status: String
    public let conclusion: String?
    public let created: Date

    public var failed: Bool { ["failure", "timed_out", "startup_failure"].contains(conclusion ?? "") }
}

/// Read-only GitHub. Public repositories need no key; private ones need a key limited to reading.
public final class GitHub {
    public enum Failure: Error, Equatable {
        case badKey, limit, notFound, offline
        public var text: String {
            switch self {
            case .badKey: return "GitHub anahtarı geçersiz ya da süresi dolmuş. Ayarlar → Hafıza bölümünden yenisini ekleyebilirsin."
            case .limit: return "GitHub şu an izin vermiyor; istek sınırına takılmış ya da anahtarın yetkisi eksik olabilir."
            case .notFound: return "Bu depoyu göremiyorum. Özel depoysa Ayarlar → Hafıza bölümüne salt okunur bir GitHub anahtarı eklemen gerekiyor."
            case .offline: return "GitHub'a ulaşamadım."
            }
        }
    }

    private let transport: HTTPTransport
    private let key: () -> String?

    public init(transport: HTTPTransport, key: @escaping () -> String?) {
        self.transport = transport
        self.key = key
    }

    public static func isRepo(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z0-9-]{1,39}/[A-Za-z0-9._-]{1,100}$"#, options: .regularExpression) != nil && !text.hasSuffix("/..") && !text.hasSuffix("/.")
    }

    private func get(_ path: String) async throws -> JSONValue {
        guard let url = URL(string: "https://api.github.com/" + path) else { throw Failure.notFound }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let key = key(), !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await transport.send(request) else { throw Failure.offline }
        switch response.statusCode {
        case 200: break
        case 401: throw Failure.badKey
        case 403, 429: throw Failure.limit
        case 404: throw Failure.notFound
        default: throw Failure.offline
        }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw Failure.offline }
        return value
    }

    private static func date(_ text: String?) -> Date { text.flatMap { ISO8601DateFormatter().date(from: $0) } ?? .distantPast }
    private static func line(_ text: String?) -> String { String((text ?? "").split(separator: "\n").first?.prefix(90) ?? "") }

    public func runs(_ repo: String) async throws -> [BuildRun] {
        guard Self.isRepo(repo) else { throw Failure.notFound }
        return (try await get("repos/\(repo)/actions/runs?per_page=15"))["workflow_runs"]?.arrayValue?.compactMap { run in
            guard case .number(let id)? = run["id"] else { return nil }
            return BuildRun(id: Int(id), name: Self.line(run["name"]?.stringValue), title: Self.line(run["display_title"]?.stringValue),
                            branch: run["head_branch"]?.stringValue ?? "", status: run["status"]?.stringValue ?? "",
                            conclusion: run["conclusion"]?.stringValue, created: Self.date(run["created_at"]?.stringValue))
        } ?? []
    }

    public func commits(_ repo: String) async throws -> [(title: String, date: Date)] {
        guard Self.isRepo(repo) else { throw Failure.notFound }
        return (try await get("repos/\(repo)/commits?per_page=3")).arrayValue?.map {
            (Self.line($0["commit"]?["message"]?.stringValue), Self.date($0["commit"]?["author"]?["date"]?.stringValue))
        } ?? []
    }

    /// Repositories the key can see, used to match a project by its name.
    public func repositories() async throws -> [String] {
        (try await get("user/repos?per_page=100&sort=pushed")).arrayValue?.compactMap { $0["full_name"]?.stringValue } ?? []
    }

    public static func match(_ project: String, in repos: [String]) -> String? {
        func key(_ s: String) -> String { WakeWord.fold(s).filter { $0.isLetter || $0.isNumber } }
        let hits = repos.filter { key(String($0.split(separator: "/").last ?? "")) == key(project) && isRepo($0) }
        return hits.count == 1 ? hits[0] : nil
    }

    public static func ago(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return "az önce" }
        if minutes < 60 { return "\(minutes) dakika önce" }
        if minutes < 48 * 60 { return "\(minutes / 60) saat önce" }
        return "\(minutes / 1440) gün önce"
    }

    public static func sentence(_ runs: [BuildRun], project: String, now: Date) -> String {
        guard let run = runs.max(by: { $0.created < $1.created }) else { return "\(project) için derleme kaydı yok." }
        let when = ago(run.created, now: now)
        if run.status != "completed" { return "\(project): son derleme hâlâ sürüyor, \(when) başladı." }
        if run.failed { return "\(project): son derleme başarısız oldu (\(when)): \(run.title)." }
        if run.conclusion == "success" { return "\(project): son derleme geçti (\(when)): \(run.title)." }
        return "\(project): son derleme tamamlanmadı, iptal edilmiş ya da atlanmış (\(when))."
    }

    public static func sentence(_ commits: [(title: String, date: Date)], project: String, now: Date) -> String {
        guard !commits.isEmpty else { return "\(project) için değişiklik kaydı yok." }
        return "\(project) son değişiklikler: " + commits.map { "\($0.title) (\(ago($0.date, now: now)))" }.joined(separator: "; ") + "."
    }

    /// Only a finished failure on the main branch that was not seen before. The first look only sets the starting point.
    public static func news(_ runs: [BuildRun], lastSeen: Int?) -> (failure: BuildRun?, lastSeen: Int?) {
        let done = runs.filter { $0.status == "completed" && ["main", "master"].contains($0.branch) }.sorted { $0.id < $1.id }
        guard let newest = done.last else { return (nil, lastSeen) }
        guard let lastSeen else { return (nil, newest.id) }
        return (newest.id > lastSeen && newest.failed ? newest : nil, max(lastSeen, newest.id))
    }
}

extension Settings {
    /// Fall silent the moment somebody speaks over ATLAS.
    public var instantPause: Bool {
        get { defaults.object(forKey: "instantPause") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "instantPause") }
    }
    public var watchBuilds: Bool {
        get { defaults.object(forKey: "watchBuilds") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "watchBuilds") }
    }
}
