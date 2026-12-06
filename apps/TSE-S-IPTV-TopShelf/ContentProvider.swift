import CatalogStore
@preconcurrency import TVServices

/// Shows favourites and continue-watching on the Apple TV home screen. Reads the small snapshot the
/// app writes to the App Group, so it never touches the network or the catalogue database.
final class ContentProvider: TVTopShelfContentProvider {
    static let appGroup = "group.cloud.thesoftwareengineer.tse-s-iptv"

    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        completionHandler(makeContent())
    }

    private func makeContent() -> (any TVTopShelfContent)? {
        guard let snapshot = TopShelfSnapshot.load(appGroup: Self.appGroup) else { return nil }
        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []

        let continueItems = snapshot.continueWatching.map { item(from: $0, shape: .hdtv) }
        if !continueItems.isEmpty {
            let c = TVTopShelfItemCollection(items: continueItems)
            c.title = "Continue Watching"
            sections.append(c)
        }
        let channelItems = snapshot.favouriteChannels.map { item(from: $0, shape: .square) }
        if !channelItems.isEmpty {
            let c = TVTopShelfItemCollection(items: channelItems)
            c.title = "Favourite Channels"
            sections.append(c)
        }
        return sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections)
    }

    private func item(from s: TopShelfSnapshot.Item, shape: TVTopShelfSectionedItem.ImageShape) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: s.deepLink.absoluteString)
        item.title = s.title
        item.imageShape = shape
        if let url = s.imageURL { item.setImageURL(url, for: [.screenScale1x, .screenScale2x]) }
        if let progress = s.progress { item.playbackProgress = progress }
        item.playAction = TVTopShelfAction(url: s.deepLink)
        item.displayAction = TVTopShelfAction(url: s.deepLink)
        return item
    }
}
