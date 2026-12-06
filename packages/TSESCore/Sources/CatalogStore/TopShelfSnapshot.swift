import Foundation

/// A small JSON file in the App Group that the Top Shelf extension reads. The app rewrites it whenever
/// favourites or continue-watching change, so the extension never needs to open SwiftData or the network.
public struct TopShelfSnapshot: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var title: String
        public var imageURL: URL?
        /// `tse-s-iptv://play/live/123`, `tse-s-iptv://play/movie/45`, `tse-s-iptv://series/9`
        public var deepLink: URL
        public var progress: Double?

        public init(title: String, imageURL: URL?, deepLink: URL, progress: Double? = nil) {
            self.title = title; self.imageURL = imageURL; self.deepLink = deepLink; self.progress = progress
        }
    }

    public var continueWatching: [Item]
    public var favouriteChannels: [Item]
    public var updatedAt: Date

    public init(continueWatching: [Item] = [], favouriteChannels: [Item] = [], updatedAt: Date = Date()) {
        self.continueWatching = continueWatching
        self.favouriteChannels = favouriteChannels
        self.updatedAt = updatedAt
    }

    public static func fileURL(appGroup: String) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Library/Caches/TopShelf.json")
    }

    public static func load(appGroup: String) -> TopShelfSnapshot? {
        guard let url = fileURL(appGroup: appGroup), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TopShelfSnapshot.self, from: data)
    }

    public func save(appGroup: String) {
        guard let url = Self.fileURL(appGroup: appGroup), let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
