import CatalogStore
import RecordKit
import SwiftUI
import XtreamKit

/// Category rows of posters.
struct FilmsView: View {
    @Environment(AppModel.self) private var model
    @State private var rows: [(category: CachedCategory, films: [VODStream])] = []
    /// The catalogue version the rows were built from: the tab bar shows and hides this screen as focus
    /// passes over it, and it must not rebuild every time.
    @State private var loadedVersion: Int?
    @State private var search = ""
    @State private var results: [VODStream] = []
    @State private var matchedCategories: [CachedCategory] = []
    @State private var searching = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.s(20)) {
                if !search.isEmpty {
                    CategoryMatchesRow(kind: .movie, categories: matchedCategories)
                    if results.isEmpty && searching {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, Metrics.s(80))
                    } else if results.isEmpty && matchedCategories.isEmpty {
                        EmptyStateView(symbol: "magnifyingglass", title: "Nothing found",
                                       message: "No films or categories match. Try a shorter search.").padding(.top, Metrics.s(80))
                    } else if !results.isEmpty {
                        if !matchedCategories.isEmpty { SearchSectionHeader(title: "Films").padding(.leading, Metrics.edge) }
                        posterGrid(results)
                    }
                } else if rows.isEmpty {
                    EmptyStateView(symbol: "film", title: model.isRefreshing || loadedVersion == nil ? "Loading films…" : "No films",
                                   message: "Your provider hasn't listed any films.").padding(.top, Metrics.s(120))
                } else {
                    ForEach(rows, id: \.category.key) { row in
                        ShelfRow(title: row.category.name) {
                            ForEach(row.films) { f in
                                NavigationLink(value: f) { poster(f) }.cardButtonStyle()
                            }
                            if row.films.count >= Self.shelfLimit { SeeAllTile(route: CategoryRoute(row.category)) }
                        }
                    }
                }
            }
            .padding(.vertical, Metrics.s(40))
        }
        .searchable(text: $search, prompt: "Search films and categories")
        .navigationDestination(for: VODStream.self) { FilmDetailView(film: $0).screenBackground() }
        .navigationDestination(for: CategoryRoute.self) { CategoryGridView(route: $0).screenBackground() }
        .wrappedInNavigation()
        .task(id: model.catalogVersion) { await load() }
        .task(id: "\(search)|\(loadedVersion ?? -1)") { await runSearch() }
    }

    static let shelfLimit = 40

    private func poster(_ f: VODStream) -> some View {
        PosterTile(url: f.posterURL, name: f.name, symbol: "film")
    }

    private func posterGrid(_ films: [VODStream]) -> some View {
        PosterGrid { ForEach(films) { f in NavigationLink(value: f) { poster(f) }.cardButtonStyle() } }
    }

    private func load() async {
        let version = model.catalogVersion
        guard loadedVersion != version, let lib = model.catalog(), let profileID = model.profileID else { return }
        let shelves = await CatalogShelves.films(container: model.container, profileID: profileID, perCategory: Self.shelfLimit)
        guard !Task.isCancelled else { return }
        rows = lib.categories(.movie).compactMap { c in shelves[c.categoryID].map { (c, $0) } }
        loadedVersion = version
    }

    /// Categories show at once (the shelves already know which have films); titles are searched on a
    /// background context after a pause in typing, so the keyboard never waits for a scan of every film.
    private func runSearch() async {
        let q = search
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty, let lib = model.catalog(), let profileID = model.profileID else {
            results = []; matchedCategories = []; searching = false
            return
        }
        searching = true
        let withFilms = Set(rows.map(\.category.categoryID))
        matchedCategories = lib.categories(.movie, matching: q).filter { withFilms.contains($0.categoryID) }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let found = await CatalogShelves.searchFilms(container: model.container, profileID: profileID, query: q, limit: 120)
        guard !Task.isCancelled else { return }
        results = found
        searching = false
    }
}

/// Plot, cast, rating, trailer, Play / Download.
struct FilmDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    let film: VODStream
    @State private var details: MediaDetails?
    @State private var resume: Double?
    @State private var isFavourite = false

    /// Side by side on the TV, iPad and Mac; poster above the details on iPhone.
    private var compact: Bool { sizeClass == .compact }

    var body: some View {
        detailScroll(compact) {
        (compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: Metrics.s(60)))) {
            Artwork(url: details?.posterURL ?? film.posterURL, placeholderSymbol: "film")
                .frame(width: compact ? 200 : Metrics.s(440), height: compact ? 300 : Metrics.s(660))
                .frame(maxWidth: compact ? .infinity : nil)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: Metrics.s(24)) {
                Text(film.name).font(.largeTitle.weight(.bold)).lineLimit(2)
                HStack(spacing: Metrics.s(24)) {
                    if let r = details?.rating ?? film.rating, r > 0 { Label(String(format: "%.1f", r), systemImage: "star.fill") }
                    if let d = Format.duration(details?.durationSeconds.map(Double.init)) { Text(d) }
                    if let y = details?.releaseDate { Text(y) }
                    if let g = details?.genre { Text(g) }
                    Text(film.containerExtension.uppercased()).font(.caption.weight(.bold)).padding(.horizontal, 8)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary))
                }
                .foregroundStyle(.secondary)
                .font(compact ? .caption : nil)
                if let plot = details?.plot { Text(plot).font(.body).lineLimit(compact ? nil : 6) }
                if let cast = details?.cast { Text("Cast: \(cast)").font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                if let dir = details?.director { Text("Director: \(dir)").font(.callout).foregroundStyle(.secondary) }
                (compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: Metrics.s(30)))) {
                    if let resume {
                        Button { model.play(.film(film)) } label: { Label("Resume from \(Format.clock(resume))", systemImage: "play.fill") }
                        Button { playFromStart() } label: { Label("Play from start", systemImage: "backward.end.fill") }
                    } else {
                        Button { model.play(.film(film)) } label: { Label("Play", systemImage: "play.fill") }
                    }
                    if AppConfig.recordingEnabled {
                        DownloadControl(state: model.downloads.state(.movie, id: film.id), name: film.name) {
                            Task {
                                guard let client = model.client else { return }
                                await model.downloads.enqueueFilm(client: client, film: film, details: details)
                                model.toast = "Downloading \(film.name)"
                            }
                        }
                    }
                    Button {
                        isFavourite = model.catalog()?.toggleFavourite(.movie, itemID: film.id, title: film.name, imageURL: film.posterURL) ?? false
                    } label: { Label(isFavourite ? "Favourite" : "Add to Favourites", systemImage: isFavourite ? "heart.fill" : "heart") }
                }
                .actionButtonStyle()
                if let t = details?.youtubeTrailer {
                    Text("Trailer on YouTube: \(t)").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !compact { Spacer() }
        }
        .padding(compact ? 16 : Metrics.s(80))
        }
        .task {
            resume = model.catalog()?.resumePosition(kind: .movie, itemID: film.id)
            isFavourite = model.catalog()?.isFavourite(.movie, film.id) ?? false
            details = try? await model.client?.vodInfo(id: film.id).details
        }
    }

    private func playFromStart() {
        model.catalog()?.saveProgress(kind: .movie, itemID: film.id, title: film.name, position: 0, duration: 0)
        model.play(.film(film))
    }
}

struct SeriesView: View {
    @Environment(AppModel.self) private var model
    @State private var rows: [(category: CachedCategory, series: [SeriesSummary])] = []
    @State private var loadedVersion: Int?  // see FilmsView
    @State private var search = ""
    @State private var results: [SeriesSummary] = []
    @State private var matchedCategories: [CachedCategory] = []
    @State private var searching = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.s(20)) {
                if !search.isEmpty {
                    CategoryMatchesRow(kind: .series, categories: matchedCategories)
                    if results.isEmpty && searching {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, Metrics.s(80))
                    } else if results.isEmpty && matchedCategories.isEmpty {
                        EmptyStateView(symbol: "magnifyingglass", title: "Nothing found",
                                       message: "No series or categories match. Try a shorter search.").padding(.top, Metrics.s(80))
                    } else if !results.isEmpty {
                        if !matchedCategories.isEmpty { SearchSectionHeader(title: "Series").padding(.leading, Metrics.edge) }
                        PosterGrid { ForEach(results) { s in NavigationLink(value: s) { poster(s) }.cardButtonStyle() } }
                    }
                } else if rows.isEmpty {
                    EmptyStateView(symbol: "play.rectangle.on.rectangle", title: model.isRefreshing || loadedVersion == nil ? "Loading series…" : "No series",
                                   message: "Your provider hasn't listed any series.").padding(.top, Metrics.s(120))
                } else {
                    ForEach(rows, id: \.category.key) { row in
                        ShelfRow(title: row.category.name) {
                            ForEach(row.series) { s in NavigationLink(value: s) { poster(s) }.cardButtonStyle() }
                            if row.series.count >= FilmsView.shelfLimit { SeeAllTile(route: CategoryRoute(row.category)) }
                        }
                    }
                }
            }
            .padding(.vertical, Metrics.s(40))
        }
        .searchable(text: $search, prompt: "Search series and categories")
        .navigationDestination(for: SeriesSummary.self) { SeriesDetailView(series: $0).screenBackground() }
        .navigationDestination(for: CategoryRoute.self) { CategoryGridView(route: $0).screenBackground() }
        .wrappedInNavigation()
        .task(id: model.catalogVersion) { await load() }
        .task(id: "\(search)|\(loadedVersion ?? -1)") { await runSearch() }
    }

    private func poster(_ s: SeriesSummary) -> some View {
        PosterTile(url: s.coverURL, name: s.name, symbol: "play.rectangle.on.rectangle")
    }

    private func load() async {
        let version = model.catalogVersion
        guard loadedVersion != version, let lib = model.catalog(), let profileID = model.profileID else { return }
        let shelves = await CatalogShelves.series(container: model.container, profileID: profileID, perCategory: FilmsView.shelfLimit)
        guard !Task.isCancelled else { return }
        rows = lib.categories(.series).compactMap { c in shelves[c.categoryID].map { (c, $0) } }
        loadedVersion = version
    }

    /// See FilmsView.runSearch.
    private func runSearch() async {
        let q = search
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty, let lib = model.catalog(), let profileID = model.profileID else {
            results = []; matchedCategories = []; searching = false
            return
        }
        searching = true
        let withSeries = Set(rows.map(\.category.categoryID))
        matchedCategories = lib.categories(.series, matching: q).filter { withSeries.contains($0.categoryID) }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let found = await CatalogShelves.searchSeries(container: model.container, profileID: profileID, query: q, limit: 120)
        guard !Task.isCancelled else { return }
        results = found
        searching = false
    }
}

/// Season and episode picker with watched markers.
struct SeriesDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    let series: SeriesSummary
    @State private var info: SeriesInfo?
    @State private var season = 1
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.s(30)) {
            HStack(alignment: .top, spacing: Metrics.s(50)) {
                Artwork(url: info?.details.posterURL ?? series.coverURL, placeholderSymbol: "play.rectangle.on.rectangle")
                    .frame(width: sizeClass == .compact ? 96 : Metrics.s(280), height: sizeClass == .compact ? 144 : Metrics.s(420))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: Metrics.s(16)) {
                    Text(series.name).font(sizeClass == .compact ? .title2.weight(.bold) : .largeTitle.weight(.bold))
                    if let plot = info?.details.plot ?? series.plot { Text(plot).lineLimit(5).foregroundStyle(.secondary) }
                    if let info, info.seasons.count > 1 {
                        Picker("Season", selection: $season) {
                            ForEach(info.seasons, id: \.self) { Text("Season \($0)").tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: Metrics.s(900))
                    }
                }
            }
            if let error { Text(error).foregroundStyle(Theme.pink) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.s(12)) {
                    ForEach(info?.episodesBySeason[season] ?? []) { ep in episodeRow(ep) }
                }
            }
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.top, Metrics.s(40))
        .task {
            do {
                info = try await model.client?.seriesInfo(id: series.id)
                season = info?.seasons.first ?? 1
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func episodeRow(_ ep: Episode) -> some View {
        let record = model.catalog()?.record(for: .series, itemID: ep.id)
        return HStack(spacing: Metrics.s(20)) {
            Button {
                model.play(.episode(ep, seriesID: series.id, seriesName: series.name, artwork: series.coverURL))
            } label: {
                HStack(spacing: Metrics.s(24)) {
                    Text("\(ep.episodeNumber)").font(.title3.monospacedDigit()).frame(width: Metrics.s(60))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ep.title).font(.headline).lineLimit(1)
                        if let p = ep.plot { Text(p).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        if let r = record, r.progress > 0, !r.isFinished { ProgressView(value: r.progress).tint(Theme.teal).frame(width: Metrics.s(400)) }
                    }
                    Spacer()
                    if let d = Format.duration(ep.durationSeconds.map(Double.init)) { Text(d).foregroundStyle(.secondary) }
                    if record?.isFinished == true {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.teal).accessibilityLabel("Watched")
                    }
                }
                .padding(.vertical, 8)
            }
            if AppConfig.recordingEnabled {
                DownloadControl(state: model.downloads.state(.series, id: ep.id), compact: true,
                                name: "Episode \(ep.episodeNumber)") {
                    Task {
                        guard let client = model.client else { return }
                        await model.downloads.enqueueEpisode(client: client, episode: ep, seriesName: series.name, seriesID: series.id, artwork: series.coverURL)
                        model.toast = "Downloading \(series.name) S\(ep.season)E\(ep.episodeNumber)"
                    }
                }
            }
        }
    }
}

// MARK: Categories

/// A film or series category, opened from search or a shelf's "See all".
struct CategoryRoute: Hashable {
    let kind: ContentKind
    let id: String
    let name: String

    init(_ c: CachedCategory) { kind = c.kind; id = c.categoryID; name = c.name }
}

/// Categories matching a search, shown above the matching titles.
struct CategoryMatchesRow: View {
    let kind: ContentKind
    let categories: [CachedCategory]

    var body: some View {
        if !categories.isEmpty {
            ShelfRow(title: "Categories") {
                ForEach(categories, id: \.key) { c in
                    NavigationLink(value: CategoryRoute(c)) {
                        HStack(spacing: Metrics.s(16)) {
                            Image(systemName: "folder").foregroundStyle(Theme.teal)
                            Text(c.name).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, Metrics.s(28))
                        .frame(minWidth: Metrics.s(320), maxWidth: Metrics.s(520), minHeight: Metrics.s(110))
                    }
                    .cardButtonStyle()
                    .accessibilityLabel("Category: \(c.name)")
                }
            }
        }
    }
}

/// The last tile of a full shelf: opens the whole category.
struct SeeAllTile: View {
    let route: CategoryRoute
    var body: some View {
        NavigationLink(value: route) {
            VStack(spacing: Metrics.s(16)) {
                Image(systemName: "square.grid.3x3.fill").font(.system(size: Metrics.s(50))).foregroundStyle(Theme.teal)
                Text("See all").font(.callout.weight(.semibold))
            }
            .frame(width: Metrics.s(240), height: Metrics.s(360))
        }
        .cardButtonStyle()
        .accessibilityLabel("See all in \(route.name)")
    }
}

/// Every film or series in one category, loaded a page at a time.
struct CategoryGridView: View {
    @Environment(AppModel.self) private var model
    let route: CategoryRoute
    @State private var films: [VODStream] = []
    @State private var series: [SeriesSummary] = []
    @State private var exhausted = false
    @State private var loading = false
    @State private var loadedVersion: Int?
    private let pageSize = 120
    /// Start the next page this many posters (3 rows) before the end, so it is there before focus is.
    private let lookahead = 18

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.s(30)) {
                Text(route.name).font(.title2.weight(.bold)).padding(.leading, Metrics.edge)
                if films.isEmpty && series.isEmpty {
                    if exhausted {
                        EmptyStateView(symbol: "folder", title: "Nothing here", message: "Your provider hasn't listed anything in this category.")
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, Metrics.s(120))
                    }
                }
                PosterGrid {
                    if route.kind == .movie {
                        ForEach(Array(films.enumerated()), id: \.element.id) { i, f in
                            NavigationLink(value: f) { PosterTile(url: f.posterURL, name: f.name, symbol: "film") }
                                .cardButtonStyle()
                                .onAppear { if i >= films.count - lookahead { Task { await loadMore() } } }
                        }
                    } else {
                        ForEach(Array(series.enumerated()), id: \.element.id) { i, s in
                            NavigationLink(value: s) { PosterTile(url: s.coverURL, name: s.name, symbol: "play.rectangle.on.rectangle") }
                                .cardButtonStyle()
                                .onAppear { if i >= series.count - lookahead { Task { await loadMore() } } }
                        }
                    }
                }
            }
            .padding(.vertical, Metrics.s(40))
        }
        .task(id: model.catalogVersion) {
            // Coming back from a film's details must not start the grid again.
            guard loadedVersion != model.catalogVersion else { return }
            loadedVersion = model.catalogVersion
            films = []; series = []; exhausted = false; loading = false
            await loadMore()
        }
    }

    /// Loads the next page on a background context. One page at a time: posters near the end all ask.
    private func loadMore() async {
        guard !exhausted, !loading, let profileID = model.profileID else { return }
        loading = true
        defer { loading = false }
        let version = model.catalogVersion
        let count: Int
        if route.kind == .movie {
            let page = await CatalogShelves.filmsPage(container: model.container, profileID: profileID, categoryID: route.id,
                                                      offset: films.count, limit: pageSize)
            guard version == model.catalogVersion else { return }
            films += page; count = page.count
            ArtworkCache.shared.prefetch(page.prefix(24).compactMap(\.posterURL))
        } else {
            let page = await CatalogShelves.seriesPage(container: model.container, profileID: profileID, categoryID: route.id,
                                                       offset: series.count, limit: pageSize)
            guard version == model.catalogVersion else { return }
            series += page; count = page.count
            ArtworkCache.shared.prefetch(page.prefix(24).compactMap(\.coverURL))
        }
        if count < pageSize { exhausted = true }
    }
}

struct PosterGrid<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        LazyVGrid(columns: columns, spacing: Metrics.value(tv: 50, pad: 22, phone: 16)) { content }
            .padding(.horizontal, Metrics.edge)
    }

    /// Six fixed columns on the TV; elsewhere as many as fit the width.
    private var columns: [GridItem] {
        Metrics.isTV ? Array(repeating: GridItem(.fixed(240), spacing: 40), count: 6)
            : [GridItem(.adaptive(minimum: Metrics.poster, maximum: Metrics.poster * 1.25), spacing: Metrics.gap)]
    }
}

struct PosterTile: View {
    let url: URL?
    let name: String
    let symbol: String

    var body: some View {
        Artwork(url: url, placeholderSymbol: symbol)
            .frame(width: Metrics.isTV ? 240 : Metrics.poster, height: Metrics.isTV ? 360 : Metrics.poster * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .bottomLeading) {
                Text(name).font(.caption).lineLimit(2).padding(Metrics.s(10))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
            }
            .accessibilityLabel(name)
    }
}
