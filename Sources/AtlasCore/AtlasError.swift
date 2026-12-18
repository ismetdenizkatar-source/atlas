import Foundation

public enum AtlasError: Error, Equatable {
    case missingKey, invalidKey, noCredit, permission, modelNotFound, rateLimited, overloaded
    case server(status: Int)
    case offline
    case unexpected(status: Int)
    case emptyReply

    public var turkishMessage: String { "" }
    public var helpLink: URL? { nil }

    public static func from(status: Int, body: Data) -> AtlasError { .emptyReply }
    public static func from(urlError: URLError) -> AtlasError { .emptyReply }
}
