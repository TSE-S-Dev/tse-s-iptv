import Foundation

/// Where the index of items is kept. On tvOS the files live in Caches and may be purged by the system,
/// so the small index is kept in UserDefaults; that's how the app knows what was purged and can offer
/// to download it again. On macOS a JSON file next to the media is used.
public protocol MediaIndexStore: Sendable {
    func load() -> [MediaItem]
    func save(_ items: [MediaItem])
}

public struct UserDefaultsIndexStore: MediaIndexStore, @unchecked Sendable {
    let defaults: UserDefaults
    let key: String
    public init(defaults: UserDefaults = .standard, key: String = "tse-s-iptv.mediaIndex") {
        self.defaults = defaults
        self.key = key
    }
    public func load() -> [MediaItem] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([MediaItem].self, from: data)) ?? []
    }
    public func save(_ items: [MediaItem]) {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: key) }
    }
}

public struct FileIndexStore: MediaIndexStore {
    let url: URL
    public init(url: URL) { self.url = url }
    public func load() -> [MediaItem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MediaItem].self, from: data)) ?? []
    }
    public func save(_ items: [MediaItem]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: url, options: .atomic) }
    }
}

public extension Notification.Name {
    static let mediaLibraryChanged = Notification.Name("cloud.thesoftwareengineer.tse-s-iptv.mediaLibraryChanged")
}

/// Recordings and downloads on this device. Thread-safe; used by the UI, the recorder,
/// the downloader and the web server.
public actor MediaLibrary {
    public nonisolated let root: URL
    private let index: MediaIndexStore
    private var items: [String: MediaItem] = [:]

    public init(root: URL, index: MediaIndexStore) {
        self.root = root
        self.index = index
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for item in index.load() { items[item.id] = item }
    }

    /// The default library: `Caches/TSE-S/Media` (the only long-lived writable place on tvOS).
    public static func makeDefault(defaults: UserDefaults = .standard) -> MediaLibrary {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #if os(tvOS)
        return MediaLibrary(root: caches.appendingPathComponent("TSE-S/Media", isDirectory: true),
                            index: UserDefaultsIndexStore(defaults: defaults))
        #else
        let root = caches.appendingPathComponent("TSE-S/Media", isDirectory: true)
        return MediaLibrary(root: root, index: FileIndexStore(url: root.appendingPathComponent("index.json")))
        #endif
    }

    public nonisolated func fileURL(for item: MediaItem) -> URL { root.appendingPathComponent(item.fileName) }

    /// All items, newest first. Items whose files have gone are marked `purged`.
    public func all() -> [MediaItem] {
        reconcilePurged()
        return items.values.sorted { $0.createdAt > $1.createdAt }
    }

    public func item(id: String) -> MediaItem? { items[id] }

    public func upsert(_ item: MediaItem) {
        items[item.id] = item
        persist()
    }

    public func update(id: String, _ change: @Sendable (inout MediaItem) -> Void) {
        guard var item = items[id] else { return }
        change(&item)
        items[id] = item
        persist()
    }

    /// Deletes the file and forgets the item.
    public func delete(id: String) {
        guard let item = items.removeValue(forKey: id) else { return }
        try? FileManager.default.removeItem(at: fileURL(for: item))
        persist()
    }

    /// Deletes the file but keeps the entry (as `purged`), e.g. after it has been copied to the Mac.
    public func freeSpace(id: String) {
        guard var item = items[id] else { return }
        try? FileManager.default.removeItem(at: fileURL(for: item))
        item.status = .purged
        items[id] = item
        persist()
    }

    public func applyAutoClean(_ policy: AutoCleanPolicy) -> [MediaItem] {
        let doomed = policy.itemsToDelete(from: Array(items.values))
        for item in doomed { delete(id: item.id) }
        return doomed
    }

    /// Bytes used by recordings and downloads.
    public func usedBytes() -> (recordings: Int64, downloads: Int64) {
        var r: Int64 = 0, d: Int64 = 0
        for item in items.values where item.status != .purged {
            let size = (try? FileManager.default.attributesOfItem(atPath: fileURL(for: item).path)[.size] as? Int64) ?? 0
            if item.kind == .recording { r += size } else { d += size }
        }
        return (r, d)
    }

    private func reconcilePurged() {
        var changed = false
        // Only finished items have a file to lose. A paused download has none yet (its partial data is
        // the session's resume data), so a missing file doesn't mean the system cleared it.
        for (id, item) in items where item.status == .complete {
            if !FileManager.default.fileExists(atPath: fileURL(for: item).path) {
                items[id]?.status = .purged
                changed = true
            }
        }
        if changed { persist() }
    }

    private func persist() {
        index.save(Array(items.values))
        Task { @MainActor in NotificationCenter.default.post(name: .mediaLibraryChanged, object: nil) }
    }
}

/// Free space on the device.
public enum StorageInfo {
    public static func freeBytes(at url: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]) -> Int64? {
        #if os(tvOS)
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
        #else
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
        #endif
    }

    public static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
