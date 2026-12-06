import CatalogStore
import SwiftUI
import WidgetKit

/// Continue Watching and favourite channels on the Home Screen: the iPhone, iPad and Mac version of the
/// Apple TV's Top Shelf. Reads the same small snapshot the app writes to the App Group.
@main
struct TSESWidgetBundle: WidgetBundle {
    var body: some Widget {
        ContinueWatchingWidget()
    }
}

struct ContinueWatchingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TSESContinueWatching", provider: Provider()) { entry in
            WidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetTheme.background }
        }
        .configurationDisplayName("TSE-S IPTV")
        .description("Pick up where you left off, or jump to a favourite channel.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct Entry: TimelineEntry {
    struct Tile: Identifiable {
        var id: String { link.absoluteString }
        var title: String
        var image: UIImage?
        var link: URL
        var progress: Double?
    }
    let date: Date
    var continueWatching: [Tile]
    var channels: [Tile]

    static let preview = Entry(date: .now, continueWatching: [
        Tile(title: "Big Buck Bunny", image: nil, link: URL(string: "tse-s-iptv://play/movie/1")!, progress: 0.4),
        Tile(title: "Test Card Tales", image: nil, link: URL(string: "tse-s-iptv://play/episode/2")!, progress: 0.7),
    ], channels: [
        Tile(title: "TSE-S Clock", image: nil, link: URL(string: "tse-s-iptv://play/live/101")!),
        Tile(title: "Colour Wheel", image: nil, link: URL(string: "tse-s-iptv://play/live/202")!),
    ])
}

struct Provider: TimelineProvider {
    static let appGroup = "group.cloud.thesoftwareengineer.tse-s-iptv"

    func placeholder(in context: Context) -> Entry { .preview }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (Entry) -> Void) {
        if context.isPreview { return completion(.preview) }
        Task { completion(await load()) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<Entry>) -> Void) {
        Task {
            // The app asks for a reload whenever favourites or Continue Watching change.
            completion(Timeline(entries: [await load()], policy: .after(.now.addingTimeInterval(3600))))
        }
    }

    /// Widgets can't load images as they draw, so the artwork is fetched here, small and with a short timeout.
    private func load() async -> Entry {
        let snapshot = TopShelfSnapshot.load(appGroup: Self.appGroup) ?? TopShelfSnapshot()
        async let cw = tiles(Array(snapshot.continueWatching.prefix(4)))
        async let ch = tiles(Array(snapshot.favouriteChannels.prefix(4)))
        return Entry(date: .now, continueWatching: await cw, channels: await ch)
    }

    private func tiles(_ items: [TopShelfSnapshot.Item]) async -> [Entry.Tile] {
        await withTaskGroup(of: (Int, UIImage?).self) { group in
            for (i, item) in items.enumerated() {
                group.addTask { (i, await Self.image(item.imageURL)) }
            }
            var images = [Int: UIImage]()
            for await (i, image) in group { images[i] = image }
            return items.enumerated().map { i, item in
                Entry.Tile(title: item.title, image: images[i], link: item.deepLink, progress: item.progress)
            }
        }
    }

    private static func image(_ url: URL?) async -> UIImage? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: request), let image = UIImage(data: data) else { return nil }
        return image.preparingThumbnail(of: CGSize(width: 400, height: 400 * image.size.height / max(1, image.size.width)))
    }
}

enum WidgetTheme {
    static let midnight = Color(red: 0x0A / 255, green: 0x0F / 255, blue: 0x2C / 255)
    static let teal = Color(red: 0x14 / 255, green: 0xD6 / 255, blue: 0xC2 / 255)
    static let violet = Color(red: 0x8A / 255, green: 0x5C / 255, blue: 0xFF / 255)
    static var background: some View {
        ZStack {
            midnight
            RadialGradient(colors: [violet.opacity(0.3), .clear], center: .topTrailing, startRadius: 0, endRadius: 300)
        }
    }
}

struct WidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        let all = entry.continueWatching + entry.channels
        if all.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "play.tv").font(.title2).foregroundStyle(WidgetTheme.teal)
                Text("TSE-S IPTV").font(.headline)
                Text("Films you start and channels you favourite appear here.").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            switch family {
            case .systemSmall:
                TileView(tile: all[0], large: true).widgetURL(all[0].link)
            case .systemMedium:
                section(entry.continueWatching.isEmpty ? "Favourite Channels" : "Continue Watching",
                        entry.continueWatching.isEmpty ? entry.channels : entry.continueWatching, count: 3)
            default:
                VStack(alignment: .leading, spacing: 14) {
                    if !entry.continueWatching.isEmpty { section("Continue Watching", entry.continueWatching, count: 3) }
                    if !entry.channels.isEmpty { section("Favourite Channels", entry.channels, count: 3) }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func section(_ title: String, _ tiles: [Entry.Tile], count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(WidgetTheme.teal)
            HStack(spacing: 10) {
                ForEach(tiles.prefix(count)) { tile in
                    Link(destination: tile.link) { TileView(tile: tile, large: false) }
                }
                ForEach(0..<max(0, count - tiles.count), id: \.self) { _ in Color.clear }
            }
        }
    }
}

struct TileView: View {
    let tile: Entry.Tile
    let large: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottom) {
                Group {
                    if let image = tile.image {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        LinearGradient(colors: [WidgetTheme.violet.opacity(0.5), WidgetTheme.midnight], startPoint: .topLeading, endPoint: .bottomTrailing)
                            .overlay(Image(systemName: "play.rectangle").foregroundStyle(.white.opacity(0.6)))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                if let progress = tile.progress, progress > 0 {
                    ProgressView(value: progress).tint(WidgetTheme.teal).padding(.horizontal, 6).padding(.bottom, 4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(tile.title).font(large ? .caption.weight(.semibold) : .caption2).lineLimit(1)
        }
    }
}

#Preview(as: .systemMedium) {
    ContinueWatchingWidget()
} timeline: {
    Entry.preview
}
