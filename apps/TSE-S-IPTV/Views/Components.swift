import RecordKit
import SwiftUI
import XtreamKit

enum Theme {
    static let midnight = Color(red: 0x0A / 255, green: 0x0F / 255, blue: 0x2C / 255)
    static let panel = Color(red: 0x13 / 255, green: 0x1A / 255, blue: 0x3F / 255)
    static let coral = Color(red: 0xFF / 255, green: 0x8A / 255, blue: 0x5B / 255)
    static let pink = Color(red: 0xFF / 255, green: 0x4F / 255, blue: 0x7B / 255)
    static let violet = Color(red: 0x8A / 255, green: 0x5C / 255, blue: 0xFF / 255)
    static let teal = Color(red: 0x14 / 255, green: 0xD6 / 255, blue: 0xC2 / 255)
    /// Overlays on video: dark enough to read over any picture (a plain material washes out on bright frames).
    static let overlayPanel = Color(red: 0x0A / 255, green: 0x0F / 255, blue: 0x2C / 255).opacity(0.86)
    static let kite = LinearGradient(colors: [coral, pink, violet], startPoint: .topLeading, endPoint: .bottomTrailing)

    static var background: some View {
        ZStack {
            midnight
            RadialGradient(colors: [teal.opacity(0.14), .clear], center: .topLeading, startRadius: 0, endRadius: 900)
            RadialGradient(colors: [violet.opacity(0.18), .clear], center: .topTrailing, startRadius: 0, endRadius: 900)
        }
        .ignoresSafeArea()
    }
}

/// Sizes that differ between the TV (seen from the sofa), iPad and Mac, and iPhone.
@MainActor
enum Metrics {
    enum Device { case tv, pad, phone }
    static let device: Device = {
        #if os(tvOS)
        return .tv
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? .phone : .pad
        #endif
    }()
    static var isTV: Bool { device == .tv }

    static func value<T>(tv: T, pad: T, phone: T) -> T {
        switch device { case .tv: tv; case .pad: pad; case .phone: phone }
    }

    /// Poster card width; the height is 1.5 times this.
    static var poster: CGFloat { value(tv: 260, pad: 150, phone: 112) }
    /// Channel, continue-watching and recording cards (16:9).
    static var wide: CGSize { value(tv: CGSize(width: 400, height: 225), pad: CGSize(width: 260, height: 146), phone: CGSize(width: 220, height: 124)) }
    /// Space from the screen edge to content.
    static var edge: CGFloat { value(tv: 80, pad: 32, phone: 16) }
    /// Space between cards in a row.
    static var gap: CGFloat { value(tv: 40, pad: 18, phone: 12) }
    /// Padding inside panels and around overlays.
    static var panelPadding: CGFloat { value(tv: 60, pad: 28, phone: 16) }
    static var placeholderSymbol: CGFloat { value(tv: 44, pad: 28, phone: 22) }

    /// "this Apple TV", "this iPhone", "this iPad", "this Mac".
    static var deviceName: String {
        #if os(tvOS)
        return "Apple TV"
        #elseif targetEnvironment(macCatalyst)
        return "Mac"
        #else
        return device == .phone ? "iPhone" : "iPad"
        #endif
    }

    static var isMac: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return false
        #endif
    }

    /// Where recording runs, for the notes in the Guide and Library.
    static var recordingNote: String {
        if isTV { return "tvOS pauses apps that aren't on screen, so the Apple TV only records while TSE-S IPTV is open. For unattended recording, run TSE-S Dock on your Mac." }
        if isMac { return "Your Mac records while TSE-S IPTV is open, even when it's in the background." }
        return "\(deviceName == "iPhone" ? "iOS" : "iPadOS") pauses apps in the background, so this \(deviceName) only records while TSE-S IPTV is on screen. For unattended recording, run TSE-S Dock on your Mac."
    }

    /// How to record while watching.
    static var recordHint: String {
        isTV ? "Hold Select while watching a channel" : isMac ? "Press R or choose Record while watching a channel" : "Tap Record while watching a channel"
    }

    /// How to open an item's menu: "Hold Select on", "Touch and hold", "Right-click".
    static var holdVerb: String {
        isTV ? "Hold Select on" : isMac ? "Right-click" : "Touch and hold"
    }

    /// A measurement designed for the TV, scaled down for iPad and Mac and further for iPhone.
    static func s(_ tv: CGFloat) -> CGFloat { value(tv: tv, pad: (tv * 0.55).rounded(), phone: (tv * 0.4).rounded()) }
}

extension View {
    /// The TV's lifting card focus effect; on iPhone, iPad and Mac a plain button with a pointer hover effect.
    @ViewBuilder func cardButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.card)
        #else
        buttonStyle(.plain).hoverEffect(.lift)
        #endif
    }
}

extension View {
    /// The app's midnight background behind a screen. tvOS draws it once behind the tab view; iPhone, iPad
    /// and Mac draw an opaque system background on every navigation screen, so each screen sets its own.
    @ViewBuilder func screenBackground() -> some View {
        #if os(tvOS)
        self
        #else
        scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.background)
        #endif
    }
}

extension View {
    /// Scrolls on iPhone, where the details run taller than the screen; the TV keeps its fixed layout.
    @ViewBuilder func detailScroll<C: View>(_ scrolls: Bool, @ViewBuilder _ content: () -> C) -> some View {
        if scrolls { ScrollView { content() } } else { content() }
    }

    /// Bordered buttons off the TV (the TV's default buttons already look like buttons).
    @ViewBuilder func actionButtonStyle() -> some View {
        #if os(tvOS)
        self
        #else
        buttonStyle(.bordered).tint(Theme.teal)
        #endif
    }
}

/// Siri Remote commands and focus sections exist only on tvOS: elsewhere these do nothing.
extension View {
    @ViewBuilder func tvFocusSection() -> some View {
        #if os(tvOS)
        focusSection()
        #else
        self
        #endif
    }

    @ViewBuilder func tvExitCommand(perform action: @escaping () -> Void) -> some View {
        #if os(tvOS)
        onExitCommand(perform: action)
        #else
        self
        #endif
    }
}

/// The TSE-S logo (navy "TSE-S" on light blue), from the `Logo` image that design/make_icons.py renders.
struct AppLogo: View {
    var size: CGFloat = 160
    var body: some View {
        Image("Logo")
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Artwork with a branded placeholder while loading or when the provider has none.
struct Artwork: View {
    let url: URL?
    var placeholderSymbol = "tv"
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                ZStack {
                    LinearGradient(colors: [Theme.panel, Theme.violet.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: placeholderSymbol).font(.system(size: Metrics.placeholderSymbol)).foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .accessibilityHidden(true)
        .task(id: url) {
            // A cached image shows straight away, so rows scrolled back into view don't flash the placeholder.
            image = url.flatMap(ArtworkCache.shared.cached)
            guard image == nil, let url else { return }
            let loaded = await ArtworkCache.shared.load(url)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

/// Downloaded, decoded and downscaled artwork kept in memory. AsyncImage keeps nothing, so every row
/// scrolled back into view fetched and decoded its image again on the main thread.
final class ArtworkCache: @unchecked Sendable {
    static let shared = ArtworkCache()
    private let cache = NSCache<NSURL, UIImage>()
    /// Largest side in pixels: big enough for a full-height poster, small enough to decode quickly.
    private let maxPixels: CGFloat = 720

    private init() { cache.totalCostLimit = 150 * 1024 * 1024 }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    /// Loads images in the background, a few at a time, so they are ready before their rows appear.
    func prefetch(_ urls: [URL]) {
        let todo = urls.filter { cached($0) == nil }
        guard !todo.isEmpty else { return }
        Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                var next = todo.makeIterator()
                for _ in 0..<6 { if let u = next.next() { group.addTask { _ = await self.load(u) } } }
                while await group.next() != nil {
                    if let u = next.next() { group.addTask { _ = await self.load(u) } }
                }
            }
        }
    }

    func load(_ url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        guard let (data, _) = try? await URLSession.shared.data(from: url), let raw = UIImage(data: data) else { return nil }
        let scale = min(1, maxPixels / max(raw.size.width * raw.scale, raw.size.height * raw.scale))
        let target = CGSize(width: raw.size.width * raw.scale * scale, height: raw.size.height * raw.scale * scale)
        let ready = await raw.byPreparingThumbnail(ofSize: target) ?? raw.preparingForDisplay() ?? raw
        let cost = Int(ready.size.width * ready.scale * ready.size.height * ready.scale * 4)
        cache.setObject(ready, forKey: url as NSURL, cost: cost)
        return ready
    }
}

/// A focusable poster card for films and series.
struct PosterCard: View {
    let title: String
    let url: URL?
    var subtitle: String? = nil
    var progress: Double? = nil
    var symbol = "film"
    var width: CGFloat = Metrics.poster
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Artwork(url: url, placeholderSymbol: symbol)
                .frame(width: width, height: width * 1.5)
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0 {
                        ProgressView(value: progress).tint(Theme.teal).padding(10)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .cardButtonStyle()
        .accessibilityLabel(Text(subtitle.map { "\(title), \($0)" } ?? title))
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).lineLimit(1)
                if let subtitle { Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(width: width, alignment: .leading)
            .offset(y: Metrics.value(tv: 56, pad: 36, phone: 34))
        }
        .padding(.bottom, Metrics.value(tv: 60, pad: 38, phone: 36))
    }
}

/// A wide card for channels, continue-watching and recordings.
struct WideCard: View {
    let title: String
    let url: URL?
    var subtitle: String? = nil
    var progress: Double? = nil
    var badge: String? = nil
    var symbol = "tv"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                Artwork(url: url, placeholderSymbol: symbol, contentMode: .fit)
                    .frame(width: Metrics.wide.width, height: Metrics.wide.height)
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 4) {
                    if let badge {
                        Text(badge).font(.caption2.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Theme.pink, in: Capsule())
                    }
                    Text(title).font(.headline).lineLimit(1)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    if let progress, progress > 0 { ProgressView(value: progress).tint(Theme.teal) }
                }
                .padding(Metrics.value(tv: 16, pad: 10, phone: 8))
            }
            .frame(width: Metrics.wide.width, height: Metrics.wide.height)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .cardButtonStyle()
        .accessibilityLabel(Text([title, subtitle, badge].compactMap { $0 }.joined(separator: ", ")))
    }
}

/// A titled horizontal row that scrolls.
struct ShelfRow<Content: View>: View {
    let title: String
    /// A button beside the title, e.g. "Clear".
    var action: (label: String, run: () -> Void)? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.weight(.semibold))
                Spacer()
                if let action {
                    Button(action.label, action: action.run)
                        .font(Metrics.isTV ? .callout : .subheadline)
                        #if os(tvOS)
                        .buttonStyle(.bordered)
                        #else
                        .buttonStyle(.borderless)
                        #endif
                }
            }
            .padding(.horizontal, Metrics.edge)
            ScrollView(.horizontal) {
                LazyHStack(spacing: Metrics.gap) { content }
                    .padding(.horizontal, Metrics.edge)
                    .padding(.vertical, Metrics.value(tv: 30, pad: 8, phone: 6))
            }
            .scrollClipDisabled()
        }
    }
}

/// A small heading between groups of search results.
struct SearchSectionHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.headline).foregroundStyle(.secondary).padding(.top, 20).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        }
    }
}

/// A small message that slides in at the top and goes away by itself.
struct ToastModifier: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let message {
                Text(message)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 28).padding(.vertical, 14)
                    .background(Theme.overlayPanel, in: Capsule())
                    .overlay(Capsule().stroke(Theme.teal.opacity(0.6), lineWidth: 1))
                    .padding(.top, Metrics.value(tv: 40, pad: 12, phone: 8))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(4))
                        withAnimation { self.message = nil }
                    }
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.easeInOut, value: message)
    }
}

extension View {
    func toast(_ message: Binding<String?>) -> some View { modifier(ToastModifier(message: message)) }
}

enum Format {
    static func time(_ date: Date, use24Hour: Bool) -> String {
        let f = DateFormatter()
        f.dateFormat = use24Hour ? "HH:mm" : "h:mm a"
        return f.string(from: date)
    }

    static func duration(_ seconds: Double?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        let f = DateComponentsFormatter()
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        f.unitsStyle = .abbreviated
        return f.string(from: seconds)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let s = Int(max(0, seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func programme(_ p: EPGProgramme?, use24Hour: Bool) -> String? {
        guard let p else { return nil }
        return "\(time(p.start, use24Hour: use24Hour))–\(time(p.end, use24Hour: use24Hour))  \(p.title)"
    }
}

/// A flat focus highlight for long lists. The system's plain style lifts the focused row with a shadow and
/// animates it back down as focus leaves, so a fast scroll left a trail of half-lowered rows behind it.
struct ListRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ListRowBody(configuration: configuration)
    }

    private struct ListRowBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(isFocused ? Color.black : Color.white)
                .background(isFocused ? Color.white : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
                .transaction { $0.animation = nil }
        }
    }
}

extension ButtonStyle where Self == ListRowButtonStyle {
    static var listRow: ListRowButtonStyle { ListRowButtonStyle() }
}

extension View {
    /// A row of a plain List that draws nothing of its own: the button inside does the focus highlight.
    func listRowStyle() -> some View {
        listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
    }
}

/// A setting with a few choices. On iPhone, iPad and Mac it's a `Picker`. On Apple TV it pushes a page of
/// its own: SwiftUI's picker page opens blank inside a tab's navigation stack (tvOS 27).
struct ChoicePicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [Value]
    let label: (Value) -> String
    var symbol: ((Value) -> String)?

    init(_ title: String, selection: Binding<Value>, choices: [Value],
         label: @escaping (Value) -> String, symbol: ((Value) -> String)? = nil) {
        self.title = title
        _selection = selection
        self.choices = choices
        self.label = label
        self.symbol = symbol
    }

    /// Choices written out as (value, label) pairs.
    init(_ title: String, selection: Binding<Value>, options: [(Value, String)]) {
        let names = options.map(\.1)
        let values = options.map(\.0)
        self.init(title, selection: selection, choices: values) { v in values.firstIndex(of: v).map { names[$0] } ?? "" }
    }

    var body: some View {
        #if os(tvOS)
        NavigationLink {
            ChoicePage(title: title, selection: $selection, choices: choices, label: label, symbol: symbol)
        } label: {
            LabeledContent(title, value: label(selection))
        }
        #else
        Picker(title, selection: $selection) {
            ForEach(choices, id: \.self) { v in
                if let symbol { Label(label(v), systemImage: symbol(v)).tag(v) } else { Text(label(v)).tag(v) }
            }
        }
        #endif
    }
}

#if os(tvOS)
private struct ChoicePage<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [Value]
    let label: (Value) -> String
    let symbol: ((Value) -> String)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(choices, id: \.self) { v in
                Button {
                    selection = v
                    dismiss()
                } label: {
                    HStack {
                        if let symbol { Label(label(v), systemImage: symbol(v)) } else { Text(label(v)) }
                        Spacer()
                        if v == selection { Image(systemName: "checkmark").accessibilityLabel("Selected") }
                    }
                }
            }
        }
        .navigationTitle(title)
        .frame(maxWidth: Metrics.s(1100))
    }
}
#endif
