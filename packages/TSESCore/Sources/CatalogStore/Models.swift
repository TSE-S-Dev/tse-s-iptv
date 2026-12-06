import Foundation
import SwiftData
import XtreamKit

// SwiftData models for the catalogue cache. Every row carries its profile ID so several logins can coexist.
// Compound #Index declarations need tvOS 18; add them when the minimum moves up from tvOS 17.

@Model
public final class CachedCategory {
    @Attribute(.unique) public var key: String
    public var profileID: UUID
    public var kindRaw: String
    public var categoryID: String
    public var name: String
    public var sortIndex: Int
    public var isHidden: Bool = false

    public var kind: ContentKind { ContentKind(rawValue: kindRaw) ?? .live }

    public init(profileID: UUID, kind: ContentKind, category: XtreamCategory, sortIndex: Int) {
        key = "\(profileID.uuidString)|\(kind.rawValue)|\(category.id)"
        self.profileID = profileID
        kindRaw = kind.rawValue
        categoryID = category.id
        name = category.name
        self.sortIndex = sortIndex
    }
}

@Model
public final class CachedChannel {
    @Attribute(.unique) public var key: String
    public var profileID: UUID
    public var streamID: Int
    public var number: Int?
    public var name: String
    public var searchName: String
    public var iconURL: URL?
    public var epgChannelID: String?
    public var categoryID: String?
    public var hasArchive: Bool
    public var archiveDays: Int
    public var sortIndex: Int

    public init(profileID: UUID, stream: LiveStream, sortIndex: Int) {
        key = "\(profileID.uuidString)|\(stream.id)"
        self.profileID = profileID
        streamID = stream.id
        number = stream.number
        name = stream.name
        searchName = stream.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        iconURL = stream.iconURL
        epgChannelID = stream.epgChannelID
        categoryID = stream.categoryID
        hasArchive = stream.hasArchive
        archiveDays = stream.archiveDurationDays
        self.sortIndex = sortIndex
    }

    public var liveStream: LiveStream {
        LiveStream(id: streamID, number: number, name: name, iconURL: iconURL, epgChannelID: epgChannelID,
                   categoryID: categoryID, hasArchive: hasArchive, archiveDurationDays: archiveDays)
    }
}

@Model
public final class CachedVOD {
    @Attribute(.unique) public var key: String
    public var profileID: UUID
    public var streamID: Int
    public var name: String
    public var searchName: String
    public var posterURL: URL?
    public var rating: Double?
    public var categoryID: String?
    public var containerExtension: String
    public var added: Date?
    public var sortIndex: Int

    public init(profileID: UUID, stream: VODStream, sortIndex: Int) {
        key = "\(profileID.uuidString)|\(stream.id)"
        self.profileID = profileID
        streamID = stream.id
        name = stream.name
        searchName = stream.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        posterURL = stream.posterURL
        rating = stream.rating
        categoryID = stream.categoryID
        containerExtension = stream.containerExtension
        added = stream.added
        self.sortIndex = sortIndex
    }

    public var vodStream: VODStream {
        VODStream(id: streamID, name: name, posterURL: posterURL, rating: rating, categoryID: categoryID, containerExtension: containerExtension)
    }
}

@Model
public final class CachedSeries {
    @Attribute(.unique) public var key: String
    public var profileID: UUID
    public var seriesID: Int
    public var name: String
    public var searchName: String
    public var coverURL: URL?
    public var plot: String?
    public var rating: Double?
    public var categoryID: String?
    public var lastModified: Date?
    public var sortIndex: Int

    public init(profileID: UUID, series: SeriesSummary, sortIndex: Int) {
        key = "\(profileID.uuidString)|\(series.id)"
        self.profileID = profileID
        seriesID = series.id
        name = series.name
        searchName = series.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        coverURL = series.coverURL
        plot = series.plot
        rating = series.rating
        categoryID = series.categoryID
        lastModified = series.lastModified
        self.sortIndex = sortIndex
    }

    public var summary: SeriesSummary {
        var s = SeriesSummary(id: seriesID, name: name, coverURL: coverURL, plot: plot, categoryID: categoryID)
        s.rating = rating
        return s
    }
}

@Model
public final class CachedProgramme {
    @Attribute(.unique) public var key: String
    public var profileID: UUID
    public var channelID: String
    public var title: String
    public var desc: String?
    public var start: Date
    public var end: Date
    public var hasArchive: Bool

    public init(profileID: UUID, programme: EPGProgramme) {
        key = "\(profileID.uuidString)|\(programme.id)"
        self.profileID = profileID
        channelID = programme.channelID
        title = programme.title
        desc = programme.description
        start = programme.start
        end = programme.end
        hasArchive = programme.hasArchive
    }

    public var programme: EPGProgramme {
        EPGProgramme(channelID: channelID, title: title, description: desc, start: start, end: end, hasArchive: hasArchive)
    }
}

/// A favourite channel, film or series.
@Model
public final class Favourite {
    @Attribute(.unique) public var key: String
    public var profileID: UUID
    public var kindRaw: String
    public var itemID: Int
    public var title: String
    public var imageURL: URL?
    public var addedAt: Date

    public var kind: ContentKind { ContentKind(rawValue: kindRaw) ?? .live }

    public init(profileID: UUID, kind: ContentKind, itemID: Int, title: String, imageURL: URL?) {
        key = Favourite.key(profileID, kind, itemID)
        self.profileID = profileID
        kindRaw = kind.rawValue
        self.itemID = itemID
        self.title = title
        self.imageURL = imageURL
        addedAt = Date()
    }

    public static func key(_ profileID: UUID, _ kind: ContentKind, _ itemID: Int) -> String {
        "\(profileID.uuidString)|\(kind.rawValue)|\(itemID)"
    }
}

/// Recently watched entry, which doubles as the resume point for films and episodes.
@Model
public final class WatchRecord {
    @Attribute(.unique) public var key: String
    public var profileID: UUID
    /// `live`, `movie`, or `series` (for episodes; `itemID` is the episode ID and `seriesID` the parent).
    public var kindRaw: String
    public var itemID: Int
    public var seriesID: Int?
    public var title: String
    public var subtitle: String?
    public var imageURL: URL?
    public var containerExtension: String?
    public var position: Double
    public var duration: Double
    public var lastWatched: Date

    public var kind: ContentKind { ContentKind(rawValue: kindRaw) ?? .live }
    public var progress: Double { duration > 0 ? min(1, position / duration) : 0 }
    /// Finished when within the last 5% or 2 minutes.
    public var isFinished: Bool { duration > 0 && (progress > 0.95 || duration - position < 120) }

    public init(profileID: UUID, kind: ContentKind, itemID: Int, title: String) {
        key = WatchRecord.key(profileID, kind, itemID)
        self.profileID = profileID
        kindRaw = kind.rawValue
        self.itemID = itemID
        self.title = title
        position = 0
        duration = 0
        lastWatched = Date()
    }

    public static func key(_ profileID: UUID, _ kind: ContentKind, _ itemID: Int) -> String {
        "\(profileID.uuidString)|\(kind.rawValue)|\(itemID)"
    }
}

/// When each kind of list was last refreshed from the provider.
@Model
public final class RefreshStamp {
    @Attribute(.unique) public var key: String
    public var date: Date
    public init(key: String, date: Date) { self.key = key; self.date = date }
}

public enum CatalogSchema {
    public static let models: [any PersistentModel.Type] = [
        CachedCategory.self, CachedChannel.self, CachedVOD.self, CachedSeries.self, CachedProgramme.self,
        Favourite.self, WatchRecord.self, RefreshStamp.self,
    ]

    /// The app's container. Stored in the App Group (when given) so the Top Shelf extension can read it.
    /// On tvOS only the Caches folder is writable long-term; the catalogue is re-downloadable, so that's fine,
    /// while favourites and resume points are also mirrored to `TopShelfSnapshot` / iCloud (1.2).
    public static func makeContainer(appGroup: String? = nil, inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema(models)
        let config: ModelConfiguration
        if inMemory {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            let dir = storeDirectory(appGroup: appGroup)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            config = ModelConfiguration(schema: schema, url: dir.appendingPathComponent("Catalog.store"))
        }
        return try ModelContainer(for: schema, configurations: [config])
    }

    public static func storeDirectory(appGroup: String?) -> URL {
        let fm = FileManager.default
        let base: URL
        if let appGroup, let group = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            base = group.appendingPathComponent("Library/Caches", isDirectory: true)
        } else {
            base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        }
        return base.appendingPathComponent("TSESCatalog", isDirectory: true)
    }
}
