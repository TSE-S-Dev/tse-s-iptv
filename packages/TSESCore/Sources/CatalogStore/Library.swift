import Foundation
import SwiftData
import XtreamKit

/// Main-actor helpers for the UI: favourites, recently watched / resume points and fast paged queries.
@MainActor
public struct CatalogLibrary {
    public let context: ModelContext
    public let profileID: UUID

    public init(context: ModelContext, profileID: UUID) {
        self.context = context
        self.profileID = profileID
    }

    // MARK: Favourites

    public func isFavourite(_ kind: ContentKind, _ itemID: Int) -> Bool {
        let key = Favourite.key(profileID, kind, itemID)
        return ((try? context.fetchCount(FetchDescriptor<Favourite>(predicate: #Predicate { $0.key == key }))) ?? 0) > 0
    }

    @discardableResult
    public func toggleFavourite(_ kind: ContentKind, itemID: Int, title: String, imageURL: URL?) -> Bool {
        let key = Favourite.key(profileID, kind, itemID)
        if let existing = try? context.fetch(FetchDescriptor<Favourite>(predicate: #Predicate { $0.key == key })).first {
            context.delete(existing)
            try? context.save()
            return false
        }
        context.insert(Favourite(profileID: profileID, kind: kind, itemID: itemID, title: title, imageURL: imageURL))
        try? context.save()
        return true
    }

    public func favourites(_ kind: ContentKind) -> [Favourite] {
        let raw = kind.rawValue
        let pid = profileID
        var d = FetchDescriptor<Favourite>(predicate: #Predicate { $0.profileID == pid && $0.kindRaw == raw },
                                           sortBy: [SortDescriptor(\.addedAt)])
        d.fetchLimit = 500
        return (try? context.fetch(d)) ?? []
    }

    // MARK: Watch history and resume points

    public func record(for kind: ContentKind, itemID: Int) -> WatchRecord? {
        let key = WatchRecord.key(profileID, kind, itemID)
        return try? context.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.key == key })).first
    }

    /// Saves where the user stopped. Live channels only update "recently watched".
    public func saveProgress(kind: ContentKind, itemID: Int, title: String, subtitle: String? = nil, imageURL: URL? = nil,
                             seriesID: Int? = nil, containerExtension: String? = nil, position: Double, duration: Double) {
        let rec = record(for: kind, itemID: itemID) ?? {
            let r = WatchRecord(profileID: profileID, kind: kind, itemID: itemID, title: title)
            context.insert(r)
            return r
        }()
        rec.title = title
        rec.subtitle = subtitle ?? rec.subtitle
        rec.imageURL = imageURL ?? rec.imageURL
        rec.seriesID = seriesID ?? rec.seriesID
        rec.containerExtension = containerExtension ?? rec.containerExtension
        if kind != .live {
            rec.position = max(0, position)
            rec.duration = max(rec.duration, duration)
        }
        rec.lastWatched = Date()
        try? context.save()
    }

    /// Where to resume, or nil when the item is unwatched, barely started (< 30 s) or finished.
    public func resumePosition(kind: ContentKind, itemID: Int) -> Double? {
        guard let r = record(for: kind, itemID: itemID), r.position > 30, !r.isFinished else { return nil }
        return r.position
    }

    public func continueWatching(limit: Int = 20) -> [WatchRecord] {
        let live = ContentKind.live.rawValue
        let pid = profileID
        var d = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileID == pid && $0.kindRaw != live && $0.position > 30 },
                                             sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        d.fetchLimit = limit * 2
        return Array(((try? context.fetch(d)) ?? []).filter { !$0.isFinished }.prefix(limit))
    }

    /// Takes one film or episode off Continue Watching: forgets where it stopped, so it plays from the start.
    public func removeFromContinueWatching(kind: ContentKind, itemID: Int) {
        guard let r = record(for: kind, itemID: itemID) else { return }
        r.position = 0
        try? context.save()
    }

    /// Empties Continue Watching for this profile (live channels' "recently watched" stays).
    public func clearContinueWatching() {
        let live = ContentKind.live.rawValue
        let pid = profileID
        let d = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileID == pid && $0.kindRaw != live && $0.position > 0 })
        for r in (try? context.fetch(d)) ?? [] { r.position = 0 }
        try? context.save()
    }

    public func recentChannels(limit: Int = 20) -> [WatchRecord] {
        let live = ContentKind.live.rawValue
        let pid = profileID
        var d = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileID == pid && $0.kindRaw == live },
                                             sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        d.fetchLimit = limit
        return (try? context.fetch(d)) ?? []
    }

    // MARK: Paged catalogue queries (lists of 20,000+ channels stay smooth)

    public func categories(_ kind: ContentKind, includeHidden: Bool = false) -> [CachedCategory] {
        let raw = kind.rawValue
        let pid = profileID
        let d = FetchDescriptor<CachedCategory>(
            predicate: includeHidden
                ? #Predicate { $0.profileID == pid && $0.kindRaw == raw }
                : #Predicate { $0.profileID == pid && $0.kindRaw == raw && !$0.isHidden },
            sortBy: [SortDescriptor(\.sortIndex)])
        return (try? context.fetch(d)) ?? []
    }

    /// Categories whose name contains every word of `query`, ignoring case, accents and separators,
    /// so "uk sport" finds "UK | SPORTS". Providers often list hundreds of categories.
    public func categories(_ kind: ContentKind, matching query: String, includeHidden: Bool = false) -> [CachedCategory] {
        let words = Self.searchWords(query)
        guard !words.isEmpty else { return [] }
        return categories(kind, includeHidden: includeHidden).filter { c in
            let name = c.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return words.allSatisfy { name.contains($0) }
        }
    }

    static func searchWords(_ query: String) -> [String] {
        query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "+" && $0 != "&" })
            .map(String.init)
    }

    public func channels(categoryID: String?, search: String = "", offset: Int = 0, limit: Int = 200) -> [CachedChannel] {
        let pid = profileID
        let q = search.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var d: FetchDescriptor<CachedChannel>
        if !q.isEmpty {
            d = FetchDescriptor(predicate: #Predicate { $0.profileID == pid && $0.searchName.contains(q) }, sortBy: [SortDescriptor(\.sortIndex)])
        } else if let categoryID {
            d = FetchDescriptor(predicate: #Predicate { $0.profileID == pid && $0.categoryID == categoryID }, sortBy: [SortDescriptor(\.sortIndex)])
        } else {
            d = FetchDescriptor(predicate: #Predicate { $0.profileID == pid }, sortBy: [SortDescriptor(\.sortIndex)])
        }
        d.fetchOffset = offset
        d.fetchLimit = limit
        return (try? context.fetch(d)) ?? []
    }

    public func channel(streamID: Int) -> CachedChannel? {
        let key = "\(profileID.uuidString)|\(streamID)"
        return try? context.fetch(FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.key == key })).first
    }

    public func films(categoryID: String?, search: String = "", offset: Int = 0, limit: Int = 60) -> [CachedVOD] {
        let pid = profileID
        let q = search.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var d: FetchDescriptor<CachedVOD>
        if !q.isEmpty {
            d = FetchDescriptor(predicate: #Predicate { $0.profileID == pid && $0.searchName.contains(q) }, sortBy: [SortDescriptor(\.sortIndex)])
        } else if let categoryID {
            d = FetchDescriptor(predicate: #Predicate { $0.profileID == pid && $0.categoryID == categoryID }, sortBy: [SortDescriptor(\.sortIndex)])
        } else {
            d = FetchDescriptor(predicate: #Predicate { $0.profileID == pid }, sortBy: [SortDescriptor(\.added, order: .reverse)])
        }
        d.fetchOffset = offset
        d.fetchLimit = limit
        return (try? context.fetch(d)) ?? []
    }

    public func series(categoryID: String?, search: String = "", offset: Int = 0, limit: Int = 60) -> [CachedSeries] {
        let pid = profileID
        let q = search.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var d: FetchDescriptor<CachedSeries>
        if !q.isEmpty {
            d = FetchDescriptor(predicate: #Predicate { $0.profileID == pid && $0.searchName.contains(q) }, sortBy: [SortDescriptor(\.sortIndex)])
        } else if let categoryID {
            d = FetchDescriptor(predicate: #Predicate { $0.profileID == pid && $0.categoryID == categoryID }, sortBy: [SortDescriptor(\.sortIndex)])
        } else {
            d = FetchDescriptor(predicate: #Predicate { $0.profileID == pid }, sortBy: [SortDescriptor(\.sortIndex)])
        }
        d.fetchOffset = offset
        d.fetchLimit = limit
        return (try? context.fetch(d)) ?? []
    }

    public func setCategoryHidden(_ category: CachedCategory, hidden: Bool) {
        category.isHidden = hidden
        try? context.save()
    }

    // MARK: EPG

    public func programmes(channelID: String, from: Date, to: Date) -> [EPGProgramme] {
        let pid = profileID
        let d = FetchDescriptor<CachedProgramme>(
            predicate: #Predicate { $0.profileID == pid && $0.channelID == channelID && $0.end > from && $0.start < to },
            sortBy: [SortDescriptor(\.start)])
        return ((try? context.fetch(d)) ?? []).map(\.programme)
    }

    public func nowNext(channelID: String, at date: Date = Date()) -> (now: EPGProgramme?, next: EPGProgramme?) {
        let list = programmes(channelID: channelID, from: date, to: date.addingTimeInterval(12 * 3600))
        let now = list.first { $0.isLive(at: date) }
        let next = list.first { $0.start >= (now?.end ?? date) }
        return (now, next)
    }
}
