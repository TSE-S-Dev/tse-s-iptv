import Foundation
import SwiftData
import XtreamKit

/// Downloads the provider's lists and writes them into SwiftData on a background actor.
/// Refreshes when the cache is older than `maxAge` (12 hours by default) or when forced.
@ModelActor
public actor CatalogSync {
    public static let defaultMaxAge: TimeInterval = 12 * 3600

    public func lastRefresh(profileID: UUID, kind: ContentKind) -> Date? {
        let key = Self.stampKey(profileID, kind)
        let d = FetchDescriptor<RefreshStamp>(predicate: #Predicate { $0.key == key })
        return try? modelContext.fetch(d).first?.date
    }

    public func isStale(profileID: UUID, kind: ContentKind, maxAge: TimeInterval = defaultMaxAge, now: Date = Date()) -> Bool {
        guard let last = lastRefresh(profileID: profileID, kind: kind) else { return true }
        return now.timeIntervalSince(last) > maxAge
    }

    /// Refreshes every kind that is stale (or all of them when `force`). Returns the kinds refreshed.
    @discardableResult
    public func refreshIfNeeded(client: XtreamClient, profileID: UUID, force: Bool = false,
                                maxAge: TimeInterval = defaultMaxAge) async throws -> [ContentKind] {
        var done: [ContentKind] = []
        for kind in ContentKind.allCases where force || isStale(profileID: profileID, kind: kind, maxAge: maxAge) {
            try await refresh(kind, client: client, profileID: profileID)
            done.append(kind)
        }
        return done
    }

    public func refresh(_ kind: ContentKind, client: XtreamClient, profileID: UUID) async throws {
        let categories = try await client.categories(kind)
        let hidden = hiddenCategoryIDs(profileID: profileID, kind: kind)
        try replaceCategories(categories, kind: kind, profileID: profileID, hidden: hidden)

        switch kind {
        case .live:
            let streams = try await client.liveStreams()
            try deleteAll(CachedChannel.self, profileID: profileID)
            for (i, s) in streams.enumerated() { modelContext.insert(CachedChannel(profileID: profileID, stream: s, sortIndex: i)) }
        case .movie:
            let streams = try await client.vodStreams()
            try deleteAll(CachedVOD.self, profileID: profileID)
            for (i, s) in streams.enumerated() { modelContext.insert(CachedVOD(profileID: profileID, stream: s, sortIndex: i)) }
        case .series:
            let list = try await client.series()
            try deleteAll(CachedSeries.self, profileID: profileID)
            for (i, s) in list.enumerated() { modelContext.insert(CachedSeries(profileID: profileID, series: s, sortIndex: i)) }
        }
        upsertStamp(Self.stampKey(profileID, kind))
        try modelContext.save()
    }

    /// Stores guide data (from `xmltv.php` or `get_short_epg`) and drops programmes that ended over a day ago.
    public func storeProgrammes(_ programmes: [EPGProgramme], profileID: UUID, now: Date = Date()) throws {
        for p in programmes {
            let key = "\(profileID.uuidString)|\(p.id)"
            let d = FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.key == key })
            if let existing = try modelContext.fetch(d).first {
                existing.title = p.title
                existing.desc = p.description
                existing.end = p.end
                existing.hasArchive = existing.hasArchive || p.hasArchive
            } else {
                modelContext.insert(CachedProgramme(profileID: profileID, programme: p))
            }
        }
        let cutoff = now.addingTimeInterval(-24 * 3600)
        try modelContext.delete(model: CachedProgramme.self, where: #Predicate { $0.profileID == profileID && $0.end < cutoff })
        try modelContext.save()
    }

    public func removeProfile(_ profileID: UUID) throws {
        try modelContext.delete(model: CachedCategory.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: CachedChannel.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: CachedVOD.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: CachedSeries.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: CachedProgramme.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: Favourite.self, where: #Predicate { $0.profileID == profileID })
        try modelContext.delete(model: WatchRecord.self, where: #Predicate { $0.profileID == profileID })
        let prefix = profileID.uuidString
        try modelContext.delete(model: RefreshStamp.self, where: #Predicate { $0.key.starts(with: prefix) })
        try modelContext.save()
    }

    // MARK: Helpers

    static func stampKey(_ profileID: UUID, _ kind: ContentKind) -> String { "\(profileID.uuidString)|\(kind.rawValue)" }

    private func hiddenCategoryIDs(profileID: UUID, kind: ContentKind) -> Set<String> {
        let raw = kind.rawValue
        let d = FetchDescriptor<CachedCategory>(predicate: #Predicate { $0.profileID == profileID && $0.kindRaw == raw && $0.isHidden })
        return Set(((try? modelContext.fetch(d)) ?? []).map(\.categoryID))
    }

    private func replaceCategories(_ categories: [XtreamCategory], kind: ContentKind, profileID: UUID, hidden: Set<String>) throws {
        let raw = kind.rawValue
        try modelContext.delete(model: CachedCategory.self, where: #Predicate { $0.profileID == profileID && $0.kindRaw == raw })
        for (i, c) in categories.enumerated() {
            let row = CachedCategory(profileID: profileID, kind: kind, category: c, sortIndex: i)
            row.isHidden = hidden.contains(c.id)
            modelContext.insert(row)
        }
    }

    private func deleteAll(_ type: CachedChannel.Type, profileID: UUID) throws {
        try modelContext.delete(model: CachedChannel.self, where: #Predicate { $0.profileID == profileID })
    }
    private func deleteAll(_ type: CachedVOD.Type, profileID: UUID) throws {
        try modelContext.delete(model: CachedVOD.self, where: #Predicate { $0.profileID == profileID })
    }
    private func deleteAll(_ type: CachedSeries.Type, profileID: UUID) throws {
        try modelContext.delete(model: CachedSeries.self, where: #Predicate { $0.profileID == profileID })
    }

    private func upsertStamp(_ key: String) {
        let d = FetchDescriptor<RefreshStamp>(predicate: #Predicate { $0.key == key })
        if let s = try? modelContext.fetch(d).first { s.date = Date() } else { modelContext.insert(RefreshStamp(key: key, date: Date())) }
    }
}
