import CatalogStore
import RecordKit
import SwiftData
import SwiftUI
import XtreamKit

/// Continue watching, favourite channels with live now/next, recent recordings, new films.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var continueWatching: [WatchRecord] = []
    @State private var confirmClear = false
    @State private var favourites: [Favourite] = []
    @State private var nowNext: [Int: String] = [:]
    @State private var recordings: [MediaItem] = []
    @State private var newFilms: [CachedVOD] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.s(40)) {
                header
                if !continueWatching.isEmpty {
                    ShelfRow(title: "Continue Watching", action: ("Clear", { confirmClear = true })) {
                        ForEach(continueWatching, id: \.key) { r in
                            WideCard(title: r.title, url: r.imageURL, subtitle: r.subtitle, progress: r.progress,
                                     symbol: r.kind == .movie ? "film" : "play.rectangle") { resume(r) }
                                .contextMenu {
                                    Button("Remove from Continue Watching", systemImage: "xmark.circle", role: .destructive) {
                                        remove(r)
                                    }
                                }
                        }
                    }
                    .confirmationDialog("Clear Continue Watching?", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("Clear", role: .destructive) { clearContinueWatching() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Films and episodes will start from the beginning next time.")
                    }
                }
                if !favourites.isEmpty {
                    ShelfRow(title: "Favourite Channels") {
                        ForEach(favourites, id: \.key) { f in
                            WideCard(title: f.title, url: f.imageURL, subtitle: nowNext[f.itemID], badge: "LIVE") { playChannel(f.itemID) }
                        }
                    }
                }
                if !recordings.isEmpty {
                    ShelfRow(title: "Recent Recordings") {
                        ForEach(recordings) { item in
                            WideCard(title: item.title, url: item.artworkURL, subtitle: item.channelName,
                                     badge: item.status == .inProgress ? "● REC" : nil, symbol: "record.circle") {
                                model.play(.local(item))
                            }
                        }
                    }
                }
                if !newFilms.isEmpty {
                    ShelfRow(title: "New Films") {
                        ForEach(newFilms, id: \.key) { f in
                            NavigationLink(value: f.vodStream) {
                                Artwork(url: f.posterURL, placeholderSymbol: "film").frame(width: Metrics.s(220), height: Metrics.s(330))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .cardButtonStyle()
                            .accessibilityLabel(f.name)
                        }
                    }
                }
                if continueWatching.isEmpty && favourites.isEmpty && recordings.isEmpty && newFilms.isEmpty {
                    EmptyStateView(symbol: "sparkles.tv", title: model.isRefreshing ? "Loading your playlist…" : "Nothing here yet",
                                   message: "Favourite a channel in Live TV, or start a film, and it shows up here.")
                        .padding(.top, Metrics.s(120))
                }
            }
            .padding(.vertical, Metrics.s(40))
        }
        .navigationDestination(for: VODStream.self) { FilmDetailView(film: $0).screenBackground() }
        .wrappedInNavigation()
        .task(id: "\(model.catalogVersion)-\(model.parental.isUnlocked)") { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .mediaLibraryChanged)) { _ in Task { await loadRecordings() } }
    }

    private var header: some View {
        HStack(spacing: Metrics.s(24)) {
            AppLogo(size: Metrics.s(72))
            VStack(alignment: .leading) {
                Text("TSE-S IPTV").font(.title2.weight(.bold))
                if let p = model.profiles.activeProfile {
                    Text(p.name).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.isRefreshing { ProgressView() }
        }
        .padding(.horizontal, Metrics.edge)
    }

    private func remove(_ r: WatchRecord) {
        model.catalog()?.removeFromContinueWatching(kind: r.kind, itemID: r.itemID)
        withAnimation { continueWatching.removeAll { $0.key == r.key } }
        model.updateTopShelf()
    }

    private func clearContinueWatching() {
        model.catalog()?.clearContinueWatching()
        withAnimation { continueWatching = [] }
        model.updateTopShelf()
    }

    private func load() async {
        guard let lib = model.catalog() else { return }
        continueWatching = lib.continueWatching()
        let blocked = model.blockedLiveCategoryIDs()
        favourites = lib.favourites(.live).filter { !blocked.contains(lib.channel(streamID: $0.itemID)?.categoryID ?? "") }
        newFilms = lib.films(categoryID: nil, limit: 20)
        await loadRecordings()
        model.updateTopShelf()
        for f in favourites.prefix(12) {
            guard let ch = lib.channel(streamID: f.itemID)?.liveStream else { continue }
            let nn = await model.loadNowNext(for: ch)
            nowNext[f.itemID] = Format.programme(nn.now, use24Hour: model.interface.use24HourClock)
        }
    }

    private func loadRecordings() async {
        recordings = Array(await model.library.all().filter { $0.kind == .recording && $0.isPlayable }.prefix(12))
    }

    private func playChannel(_ id: Int) {
        guard let lib = model.catalog() else { return }
        let list = favourites.compactMap { lib.channel(streamID: $0.itemID)?.liveStream }
        if let ch = list.first(where: { $0.id == id }) { model.play(.live(ch, list: list)) }
    }

    private func resume(_ r: WatchRecord) {
        let ext = r.containerExtension ?? "mp4"
        if r.kind == .movie {
            model.play(.film(VODStream(id: r.itemID, name: r.title, posterURL: r.imageURL, containerExtension: ext)))
        } else {
            var ep = Episode(id: r.itemID, episodeNumber: 0, season: 0, title: r.subtitle ?? r.title, containerExtension: ext)
            ep.imageURL = r.imageURL
            model.play(.episode(ep, seriesID: r.seriesID ?? 0, seriesName: r.title, artwork: r.imageURL))
        }
    }
}

extension View {
    /// Each tab owns a navigation stack. On iPhone its bar carries the Settings button (see `MainTabView`).
    func wrappedInNavigation() -> some View { NavigationStack { self.screenBackground().settingsButton() } }
}

extension EnvironmentValues {
    /// Set on iPhone, where Settings isn't a tab: opens it as a sheet.
    @Entry var showSettings: (() -> Void)?
}

private struct SettingsButton: ViewModifier {
    @Environment(\.showSettings) private var showSettings

    func body(content: Content) -> some View {
        #if os(iOS)
        if let showSettings {
            content.toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: showSettings) { Label("Settings", systemImage: "gearshape") }
                }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    /// On iPhone, the Settings button in the navigation bar. `wrappedInNavigation()` adds it to each tab.
    func settingsButton() -> some View { modifier(SettingsButton()) }
}
