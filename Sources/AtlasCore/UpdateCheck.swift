import Foundation

/// Reads GitHub's "latest release" answer and decides whether it is newer than the running app.
public enum UpdateCheck {
    public static let latestURL = URL(string: "https://api.github.com/repos/ismetdenizkatar-source/atlas/releases/latest")!
    public static let assetName = "ATLAS.zip"

    public struct Release: Equatable {
        public let build: Int
        public let title: String
        public let zipURL: URL
        public let notes: String
    }

    public static func parse(_ data: Data) -> Release? {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              let tag = root["tag_name"]?.stringValue,
              tag.hasPrefix("b"), let build = Int(tag.dropFirst()),
              let asset = root["assets"]?.arrayValue?.first(where: { $0["name"]?.stringValue == assetName }),
              let link = asset["browser_download_url"]?.stringValue,
              let url = URL(string: link) else { return nil }
        return Release(build: build,
                       title: root["name"]?.stringValue ?? "ATLAS \(build)",
                       zipURL: url,
                       notes: root["body"]?.stringValue ?? "")
    }

    public static func isNewer(_ release: Release, than currentBuild: String) -> Bool {
        release.build > (Int(currentBuild) ?? 0)
    }
}
