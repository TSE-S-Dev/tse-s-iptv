import CatalogStore
import PlayerKit
import RecordKit
import SwiftUI
import XtreamKit

/// Which channel has focus, kept out of LiveTVView's own state: only the preview reads it, so moving focus
/// down the channel list redraws the preview and not every row of both lists.
@MainActor
@Observable
final class LiveTVFocus {
    var channel: LiveStream?
}

/// Category list on the left, channel list in the middle, live preview with now/next on the right.
struct LiveTVView: View {
    @Environment(AppModel.self) private var model

    @State private var categories: [CachedCategory] = []
    @State private var selectedCategory: String? = Self.favouritesID
    @State private var channels: [LiveStream] = []
    @State private var favouriteIDs: Set<Int> = []
    @State private var exhausted = false
    /// Rows read from the catalogue so far: more than channels.count when hidden or locked ones were left out.
    @State private var fetched = 0
    /// Locked categories and channels left out of lists; rebuilt on reload and when the PIN locks or unlocks.
    @State private var blocked: Set<String> = []
    @State private var unlockingCategory: CategoryUnlock?
    @State private var loadedVersion: Int?
    @State private var focus = LiveTVFocus()
    @State private var showSearch = false
    @State private var showGuide = false
    @State private var optionsFor: LiveStream?

    static let favouritesID = "__favourites"
    static let allID = "__all"
    private let pageSize = 200

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Group {
            #if os(iOS)
            if sizeClass == .compact { compactLayout } else { columns }
            #else
            columns
            #endif
        }
        .wrappedInNavigation()
        .task(id: model.catalogVersion) {
            // Only when the catalogue changed: the tab bar shows this screen again every time focus passes it.
            guard loadedVersion != model.catalogVersion else { return }
            loadedVersion = model.catalogVersion
            loadCategories()
            reloadChannels()
        }
        .onChange(of: selectedCategory) { _, _ in reloadChannels() }
        .onChange(of: model.parental.isUnlocked) { _, unlocked in
            // Locking again (Lock now, or leaving the app) closes a locked category that was open.
            if !unlocked, model.parental.needsPIN(selectedCategory, profile: model.profileID) {
                selectedCategory = Self.favouritesID
            }
            reloadChannels()
        }
        .sheet(item: $unlockingCategory) { request in
            PINEntryView(mode: .unlock) { selectedCategory = request.id }.environment(model)
        }
        .fullScreenCover(isPresented: $showGuide) {
            GuideView(channels: Array(channels.prefix(60))).environment(model)
        }
        .sheet(item: $optionsFor) { ChannelOptionsView(channel: $0, list: channels).environment(model) }
        .fullScreenCover(isPresented: $showSearch) {
            ChannelSearchView { selectedCategory = $0 }.environment(model)
        }
    }

    // MARK: Columns

    /// TV, iPad and Mac: categories, channels and a preview side by side.
    private var columns: some View {
        HStack(alignment: .top, spacing: Metrics.s(40)) {
            categoryList.frame(width: Metrics.s(420)).tvFocusSection()
            channelList
                .frame(width: Metrics.s(640))
                .tvFocusSection()
            // A focus section, so pressing right from any channel reaches the Guide button at the bottom.
            LivePreview(focus: focus, fallback: channels.first, canShowGuide: !channels.isEmpty) { showGuide = true }
                .frame(maxWidth: .infinity)
                .tvFocusSection()
        }
        .padding(.horizontal, Metrics.s(60))
    }

    private var channelList: some View {
        LiveChannelList(channels: channels, favouriteIDs: favouriteIDs, emptyState: emptyState, focus: focus,
                        onOptions: { optionsFor = $0 }, onToggleFavourite: toggleFavourite, onLoadMore: loadMore)
    }

    #if os(iOS)
    /// iPhone (and narrow iPad windows): a category menu above the channel list. Tap a channel to watch.
    private var compactLayout: some View {
        channelList
            .navigationTitle(categoryName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button { selectCategory(Self.favouritesID) } label: { Label("Favourites", systemImage: "star") }
                        Button { selectCategory(Self.allID) } label: { Label("All channels", systemImage: "square.grid.2x2") }
                        Divider()
                        ForEach(categories, id: \.key) { c in
                            Button { selectCategory(c.categoryID) } label: {
                                if model.parental.needsPIN(c.categoryID, profile: model.profileID) {
                                    Label(c.name, systemImage: "lock.fill")
                                } else {
                                    Text(c.name)
                                }
                            }
                        }
                    } label: {
                        Label("Categories", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showSearch = true } label: { Label("Search", systemImage: "magnifyingglass") }
                    Button { showGuide = true } label: { Label("Guide", systemImage: "calendar") }
                        .disabled(channels.isEmpty)
                }
            }
    }

    #endif

    private var categoryName: String {
        switch selectedCategory {
        case Self.favouritesID: "Favourites"
        case Self.allID: "All channels"
        default: categories.first { $0.categoryID == selectedCategory }?.name ?? "Live TV"
        }
    }

    private func selectCategory(_ id: String) {
        if model.parental.needsPIN(id, profile: model.profileID) { unlockingCategory = CategoryUnlock(id: id) } else { selectedCategory = id }
    }

    private var categoryList: some View {
        ScrollViewReader { proxy in
            // A List, not a ScrollView of a LazyVStack: the focus engine then only sees the rows on screen.
            // With a lazy stack it weighed every row (and placeholders for unloaded ones) on each move,
            // which made moving down a long category list lag.
            List {
                Button { showSearch = true } label: { Label("Search", systemImage: "magnifyingglass") }
                    .buttonStyle(.listRow)
                    .accessibilityHint("Find channels and categories")
                    .listRowStyle()
                categoryButton(id: Self.favouritesID, name: "★ Favourites").listRowStyle()
                categoryButton(id: Self.allID, name: "All channels").listRowStyle()
                ForEach(categories, id: \.key) { c in categoryButton(id: c.categoryID, name: c.name).listRowStyle() }
            }
            .listStyle(.plain)
            // A category picked from search may be far down the list: bring it into view.
            .onChange(of: selectedCategory) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func categoryButton(id: String, name: String) -> some View {
        let needsPIN = model.parental.needsPIN(id, profile: model.profileID)
        return Button {
            if needsPIN { unlockingCategory = CategoryUnlock(id: id) } else { selectedCategory = id }
        } label: {
            HStack {
                Text(name).lineLimit(1)
                Spacer()
                if needsPIN { Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel("Locked") }
                if selectedCategory == id { Image(systemName: "chevron.right").foregroundStyle(Theme.teal) }
            }
        }
        .buttonStyle(.listRow)
        .id(id)
        .accessibilityAddTraits(selectedCategory == id ? .isSelected : [])
    }

    private var emptyState: EmptyStateView? {
        guard channels.isEmpty else { return nil }
        let favs = selectedCategory == Self.favouritesID
        return EmptyStateView(symbol: favs ? "star" : "antenna.radiowaves.left.and.right",
                              title: favs ? "No favourites yet" : "No channels",
                              message: favs ? "\(Metrics.holdVerb) a channel and choose Add to Favourites."
                                  : (model.isRefreshing ? "Loading your playlist…" : "Try another category."))
    }

    // MARK: Data

    private func loadCategories() {
        categories = model.catalog()?.categories(.live) ?? []
        loadFavouriteIDs()
    }

    private func loadFavouriteIDs() {
        favouriteIDs = Set(model.catalog()?.favourites(.live).map(\.itemID) ?? [])
    }

    private func reloadChannels() {
        channels = []
        fetched = 0
        exhausted = false
        blocked = model.blockedLiveCategoryIDs()
        loadMore()
    }

    private func loadMore() {
        guard !exhausted, let lib = model.catalog() else { return }
        var page: [LiveStream]
        if selectedCategory == Self.favouritesID {
            page = lib.favourites(.live).compactMap { lib.channel(streamID: $0.itemID) }
                .filter { !blocked.contains($0.categoryID ?? "") }.map(\.liveStream)
            exhausted = true
        } else {
            let cat = selectedCategory == Self.allID ? nil : selectedCategory
            let rows = lib.channels(categoryID: cat, search: "", offset: fetched, limit: pageSize)
            fetched += rows.count
            exhausted = rows.count < pageSize
            page = rows.filter { !blocked.contains($0.categoryID ?? "") }.map(\.liveStream)
        }
        switch model.interface.sortOrder {
        case .provider: break
        case .name: page.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .number: page.sort { ($0.number ?? .max) < ($1.number ?? .max) }
        }
        channels += page
        // Fetch logos ahead of the scroll, so rows coming into view going down are as quick as going up.
        ArtworkCache.shared.prefetch(page.compactMap(\.iconURL))
        if focus.channel == nil { focus.channel = channels.first }
    }

    private func toggleFavourite(_ ch: LiveStream) {
        let added = model.catalog()?.toggleFavourite(.live, itemID: ch.id, title: ch.name, imageURL: ch.iconURL) ?? false
        model.toast = added ? "Added \(ch.name) to Favourites" : "Removed \(ch.name) from Favourites"
        loadFavouriteIDs()
        if selectedCategory == Self.favouritesID { reloadChannels() }
        model.updateTopShelf()
    }
}

/// A locked category waiting for the PIN.
private struct CategoryUnlock: Identifiable { let id: String }

/// The middle column. Owns the focus within the list so moving between rows doesn't redraw the whole screen.
private struct LiveChannelList: View {
    @Environment(AppModel.self) private var model
    let channels: [LiveStream]
    let favouriteIDs: Set<Int>
    let emptyState: EmptyStateView?
    let focus: LiveTVFocus
    let onOptions: (LiveStream) -> Void
    let onToggleFavourite: (LiveStream) -> Void
    let onLoadMore: () -> Void
    @FocusState private var focusedID: Int?
    @State private var jumpTarget: Int?

    /// Settings › Interface › Channel list scroll speed: a move up or down skips several rows. The system
    /// has already moved focus one row by the time this runs, so this moves it on to the row we want.
    #if os(tvOS)
    private func jump(from id: Int, _ direction: MoveCommandDirection) {
        let step = model.interface.scrollSpeed.rows
        guard step > 1, let index = channels.firstIndex(where: { $0.id == id }) else { return }
        let target: Int
        switch direction {
        case .down: target = min(index + step, channels.count - 1)
        case .up: target = max(index - step, 0)
        default: return
        }
        if direction == .down, target >= channels.count - step { onLoadMore() }
        Task { @MainActor in
            await Task.yield()
            jumpTarget = channels[target].id
        }
    }
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            // A List for the same reason as the categories: the focus engine only weighs visible rows.
            List {
                    if let emptyState { emptyState.listRowStyle() }
                    ForEach(channels) { ch in
                        ChannelRow(channel: ch, showNumber: model.interface.showChannelNumbers,
                                   isRecording: model.recordings.isRecording(streamID: ch.id)) {
                            model.play(.live(ch, list: channels))
                        }
                        .focused($focusedID, equals: ch.id)
                        #if os(tvOS)
                        .onMoveCommand { jump(from: ch.id, $0) }
                        #endif
                        .id(ch.id)
                        .contextMenu {
                            Button("Channel options…") { onOptions(ch) }
                            Button(favouriteIDs.contains(ch.id) ? "Remove from Favourites" : "Add to Favourites") { onToggleFavourite(ch) }
                        }
                        .onAppear { if ch.id == channels.last?.id { onLoadMore() } }
                        .listRowStyle()
                    }
            }
            .listStyle(.plain)
            .onChange(of: focusedID) { _, id in
                guard let id else {
                    // Focus went back to the categories: return to the top so the next move right
                    // can land on the first channel (a lazy list drops rows far off screen).
                    if let first = channels.first?.id { proxy.scrollTo(first, anchor: .top) }
                    return
                }
                if let ch = channels.first(where: { $0.id == id }) { focus.channel = ch }
            }
            .onChange(of: jumpTarget) { _, target in
                guard let target else { return }
                jumpTarget = nil
                proxy.scrollTo(target)
                focusedID = target
            }
            // Moving right from the categories always lands on the first channel, not whichever row
            // happens to sit level with the category. .userInitiated applies it to remote moves too.
            .defaultFocus($focusedID, channels.first?.id, priority: .userInitiated)
            // A new category starts at the top, so that first channel is on screen to take focus.
            .onChange(of: channels.first?.id) { _, first in
                guard let first else { return }
                proxy.scrollTo(first, anchor: .top)
            }
        }
    }
}

/// The right-hand column: logo, now/next and the Guide button for the focused channel.
private struct LivePreview: View {
    @Environment(AppModel.self) private var model
    let focus: LiveTVFocus
    let fallback: LiveStream?
    let canShowGuide: Bool
    let onGuide: () -> Void
    @State private var nowNext: (now: EPGProgramme?, next: EPGProgramme?) = (nil, nil)

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.s(24)) {
            if let ch = focus.channel ?? fallback {
                Artwork(url: ch.iconURL, placeholderSymbol: "tv", contentMode: .fit)
                    .frame(height: Metrics.s(300))
                    .frame(maxWidth: .infinity)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16))
                Text(ch.name).font(.title2.weight(.bold)).lineLimit(2)
                if let now = nowNext.now {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("NOW").font(.caption.weight(.bold)).foregroundStyle(Theme.teal)
                        Text(Format.programme(now, use24Hour: model.interface.use24HourClock) ?? "").font(.headline)
                        ProgressView(value: now.progress()).tint(Theme.coral)
                        if let d = now.description { Text(d).font(.callout).foregroundStyle(.secondary).lineLimit(4) }
                    }
                } else {
                    Text("No guide information").foregroundStyle(.secondary)
                }
                if let next = nowNext.next {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("NEXT").font(.caption.weight(.bold)).foregroundStyle(Theme.violet)
                        Text(Format.programme(next, use24Hour: model.interface.use24HourClock) ?? "").font(.callout)
                    }
                }
                if ch.hasArchive {
                    Label("Catch-up: \(ch.archiveDurationDays) days", systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(action: onGuide) { Label("Guide", systemImage: "calendar") }
                .disabled(!canShowGuide)
        }
        .padding(.vertical, Metrics.s(20))
        .task(id: focus.channel?.id) {
            guard let ch = focus.channel else { return }
            try? await Task.sleep(for: .milliseconds(300))  // don't hammer the API while scrolling
            guard !Task.isCancelled else { return }
            nowNext = await model.loadNowNext(for: ch)
        }
    }
}

/// Full-screen search for channels and categories. On tvOS the search keyboard needs the whole screen,
/// so it lives here rather than above the three-column Live TV layout.
struct ChannelSearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Called with the category ID when a category is picked; Live TV then shows it.
    var onCategory: (String) -> Void = { _ in }
    @State private var search = ""
    @State private var results: [LiveStream] = []
    @State private var categories: [CachedCategory] = []
    @State private var withChannels: Set<String>?
    @State private var blocked: Set<String> = []
    @State private var searching = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.s(10)) {
                    if searching && results.isEmpty && categories.isEmpty {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, Metrics.s(60))
                    } else if !search.isEmpty && results.isEmpty && categories.isEmpty {
                        EmptyStateView(symbol: "magnifyingglass", title: "Nothing found",
                                       message: "No channels or categories match. Try a shorter search.")
                    }
                    if !categories.isEmpty {
                        SearchSectionHeader(title: "Categories")
                        ForEach(categories, id: \.key) { c in
                            Button {
                                onCategory(c.categoryID)
                                dismiss()
                            } label: {
                                HStack(spacing: Metrics.s(20)) {
                                    Image(systemName: "folder").foregroundStyle(Theme.teal).frame(width: Metrics.s(80))
                                    Text(c.name).lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, Metrics.s(12))
                            }
                            .accessibilityLabel("Category: \(c.name)")
                        }
                    }
                    if !categories.isEmpty && !results.isEmpty { SearchSectionHeader(title: "Channels") }
                    ForEach(results) { ch in
                        ChannelRow(channel: ch, showNumber: model.interface.showChannelNumbers,
                                   isRecording: model.recordings.isRecording(streamID: ch.id)) {
                            dismiss()
                            model.play(.live(ch, list: results))
                        }
                    }
                }
                .frame(width: Metrics.s(900))
                .padding(.vertical, Metrics.s(20))
            }
            .searchable(text: $search, prompt: "Search channels and categories")
            .task {
                // Once per visit, in the background: which categories have channels, and which are blocked.
                blocked = model.blockedLiveCategoryIDs()
                guard let profileID = model.profileID else { return }
                withChannels = await CatalogShelves.liveCategoriesWithChannels(container: model.container, profileID: profileID)
            }
            .task(id: "\(search)|\(withChannels == nil)") { await runSearch() }
        }
        .background(Theme.background.ignoresSafeArea())
    }

    private func runSearch() async {
        let q = search
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty, let lib = model.catalog(), let profileID = model.profileID else {
            results = []; categories = []; searching = false
            return
        }
        searching = true
        // Categories are few and already in memory: show them straight away.
        categories = lib.categories(.live, matching: q).filter {
            !blocked.contains($0.categoryID) && (withChannels?.contains($0.categoryID) ?? true)
        }
        // Wait for a pause in typing before searching every channel name.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let found = await CatalogShelves.searchChannels(container: model.container, profileID: profileID, query: q,
                                                        excluding: blocked, limit: 200)
        guard !Task.isCancelled else { return }
        results = found
        searching = false
    }
}

struct ChannelRow: View {
    let channel: LiveStream
    var showNumber = true
    var isRecording = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Metrics.s(20)) {
                if showNumber, let n = channel.number {
                    Text("\(n)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: Metrics.s(70), alignment: .trailing)
                }
                Artwork(url: channel.iconURL, placeholderSymbol: "tv", contentMode: .fit)
                    .frame(width: Metrics.s(80), height: Metrics.s(50))
                Text(channel.name).lineLimit(1)
                Spacer()
                if isRecording { Image(systemName: "record.circle.fill").foregroundStyle(Theme.pink).accessibilityLabel("Recording") }
                if channel.hasArchive { Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary).accessibilityLabel("Catch-up") }
            }
        }
        .buttonStyle(.listRow)
    }
}

extension View {
    func onFocusChange(_ action: @escaping (Bool) -> Void) -> some View {
        modifier(FocusChange(action: action))
    }
}

private struct FocusChange: ViewModifier {
    @FocusState private var isFocused: Bool
    let action: (Bool) -> Void
    func body(content: Content) -> some View {
        content.focused($isFocused).onChange(of: isFocused) { _, v in action(v) }
    }
}

/// Long-press › Channel options: decoder per channel, favourite, record.
struct ChannelOptionsView: View {
    private func record(checkConnections: Bool) {
        Task {
            guard let client = model.client else { return }
            let nn = await model.loadNowNext(for: channel)
            do {
                _ = try await model.recordings.startRecording(client: client, stream: channel, programme: nn.now, checkConnections: checkConnections)
                model.toast = "Recording \(nn.now?.title ?? channel.name)"
                dismiss()
            } catch XtreamError.connectionLimitReached(let active, let max) {
                connectionsFull = "Your provider says \(active) of \(max) connections are in use."
            } catch {
                model.toast = error.localizedDescription
                dismiss()
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let channel: LiveStream
    let list: [LiveStream]
    @State private var decoder: DecoderOverride = .default
    @State private var connectionsFull: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Watch") { dismiss(); model.play(.live(channel, list: list)) }
                    if AppConfig.recordingEnabled {
                        Button(model.recordings.isRecording(streamID: channel.id) ? "Recording…" : "Record now") {
                            record(checkConnections: true)
                        }
                        .disabled(model.recordings.isRecording(streamID: channel.id))
                    }
                }
                if let connectionsFull {
                    // The provider says every connection is in use. That may be another device, or this
                    // Apple TV's own stream that closed moments ago (providers take a while to notice).
                    Section {
                        Button("Watch and record") { dismiss(); model.play(.live(channel, list: list), recordOnStart: true) }
                        Button("Record anyway") { record(checkConnections: false) }
                    } header: {
                        Text("No free connection")
                    } footer: {
                        Text("\(connectionsFull) Watch and record uses one connection for both: you watch from the recording, a few seconds behind live. Record anyway keeps trying until a connection is free, for example once a channel you just closed is released.")
                    }
                }
                Section {
                    Picker("Decoder", selection: $decoder) {
                        ForEach(DecoderOverride.allCases) { Text($0.label).tag($0) }
                    }
                } footer: {
                    Text("Fixes a channel that breaks without changing everything else. Saved for this channel only.")
                }
            }
            .navigationTitle(channel.name)
        }
        .onAppear { decoder = ChannelDecoderOverrides(defaults: AppConfig.defaults).override(for: channel.id) }
        .onChange(of: decoder) { _, v in ChannelDecoderOverrides(defaults: AppConfig.defaults).set(v, for: channel.id) }
    }
}
