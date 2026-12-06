import Foundation
import SwiftData
import XtreamKit

/// The rows of the Films and Series screens: the first few titles of every category.
///
/// Built in one pass over the table on a background context. Asking for each category in turn meant one
/// query per category, each scanning the whole table (there is no index on category before tvOS 18), all on
/// the main thread: moving along the tab bar past Films or Series froze the remote for seconds.
public enum CatalogShelves {
    /// Category ID → its first `perCategory` films, in provider order.
    public static func films(container: ModelContainer, profileID: UUID, perCategory: Int) async -> [String: [VODStream]] {
        await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            let d = FetchDescriptor<CachedVOD>(predicate: #Predicate { $0.profileID == profileID },
                                               sortBy: [SortDescriptor(\.sortIndex)])
            var out: [String: [VODStream]] = [:]
            try? context.enumerate(d, batchSize: 2000) { v in
                guard let c = v.categoryID, out[c, default: []].count < perCategory else { return }
                out[c, default: []].append(v.vodStream)
            }
            return out
        }.value
    }

    /// Category ID → its first `perCategory` series, in provider order.
    public static func series(container: ModelContainer, profileID: UUID, perCategory: Int) async -> [String: [SeriesSummary]] {
        await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            let d = FetchDescriptor<CachedSeries>(predicate: #Predicate { $0.profileID == profileID },
                                                  sortBy: [SortDescriptor(\.sortIndex)])
            var out: [String: [SeriesSummary]] = [:]
            try? context.enumerate(d, batchSize: 2000) { s in
                guard let c = s.categoryID, out[c, default: []].count < perCategory else { return }
                out[c, default: []].append(s.summary)
            }
            return out
        }.value
    }

    /// Live TV categories that have at least one channel, from one pass over the channels. Search used to
    /// ask this of every matching category in turn, each a scan of the whole channel table on the main thread.
    public static func liveCategoriesWithChannels(container: ModelContainer, profileID: UUID) async -> Set<String> {
        await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            var d = FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.profileID == profileID })
            d.propertiesToFetch = [\.categoryID]
            var out = Set<String>()
            try? context.enumerate(d, batchSize: 5000) { if let c = $0.categoryID { out.insert(c) } }
            return out
        }.value
    }

    /// Channels whose name contains `query`, in provider order, leaving out the given categories.
    /// Runs on a background context so typing in search doesn't wait for it.
    public static func searchChannels(container: ModelContainer, profileID: UUID, query: String,
                                      excluding blocked: Set<String>, limit: Int) async -> [LiveStream] {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard !q.isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            var d = FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.profileID == profileID && $0.searchName.contains(q) },
                                                   sortBy: [SortDescriptor(\.sortIndex)])
            d.fetchLimit = limit
            var out: [LiveStream] = []
            // Pages, stopping once there are enough: a one-letter search matches most channels.
            while out.count < limit, !Task.isCancelled {
                guard let page = try? context.fetch(d), !page.isEmpty else { break }
                out += page.filter { !blocked.contains($0.categoryID ?? "") }.prefix(limit - out.count).map(\.liveStream)
                if page.count < limit { break }
                d.fetchOffset = (d.fetchOffset ?? 0) + page.count
            }
            return out
        }.value
    }

    /// Films whose name contains `query`, in provider order, on a background context.
    public static func searchFilms(container: ModelContainer, profileID: UUID, query: String, limit: Int) async -> [VODStream] {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard !q.isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) {
            var d = FetchDescriptor<CachedVOD>(predicate: #Predicate { $0.profileID == profileID && $0.searchName.contains(q) },
                                               sortBy: [SortDescriptor(\.sortIndex)])
            d.fetchLimit = limit
            return ((try? ModelContext(container).fetch(d)) ?? []).map(\.vodStream)
        }.value
    }

    /// Series whose name contains `query`, in provider order, on a background context.
    public static func searchSeries(container: ModelContainer, profileID: UUID, query: String, limit: Int) async -> [SeriesSummary] {
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard !q.isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) {
            var d = FetchDescriptor<CachedSeries>(predicate: #Predicate { $0.profileID == profileID && $0.searchName.contains(q) },
                                                  sortBy: [SortDescriptor(\.sortIndex)])
            d.fetchLimit = limit
            return ((try? ModelContext(container).fetch(d)) ?? []).map(\.summary)
        }.value
    }

    /// One page of a film category, in provider order, on a background context. Without an index
    /// (SwiftData has none before tvOS 18) each page scans the table, so it must not run on the main thread.
    public static func filmsPage(container: ModelContainer, profileID: UUID, categoryID: String,
                                 offset: Int, limit: Int) async -> [VODStream] {
        await Task.detached(priority: .userInitiated) {
            var d = FetchDescriptor<CachedVOD>(predicate: #Predicate { $0.profileID == profileID && $0.categoryID == categoryID },
                                               sortBy: [SortDescriptor(\.sortIndex)])
            d.fetchOffset = offset
            d.fetchLimit = limit
            return ((try? ModelContext(container).fetch(d)) ?? []).map(\.vodStream)
        }.value
    }

    /// One page of a series category; see `filmsPage`.
    public static func seriesPage(container: ModelContainer, profileID: UUID, categoryID: String,
                                  offset: Int, limit: Int) async -> [SeriesSummary] {
        await Task.detached(priority: .userInitiated) {
            var d = FetchDescriptor<CachedSeries>(predicate: #Predicate { $0.profileID == profileID && $0.categoryID == categoryID },
                                                  sortBy: [SortDescriptor(\.sortIndex)])
            d.fetchOffset = offset
            d.fetchLimit = limit
            return ((try? ModelContext(container).fetch(d)) ?? []).map(\.summary)
        }.value
    }
}
