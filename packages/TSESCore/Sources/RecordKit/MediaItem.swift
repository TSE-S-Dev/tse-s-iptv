import Foundation
import XtreamKit

/// A recording or download, as stored in the library and listed by `/api/items`.
public struct MediaItem: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case recording, download }
    public enum Status: String, Codable, Sendable { case queued, inProgress, paused, complete, failed, purged }

    /// A stretch of a recording that was lost while reconnecting.
    public struct Gap: Codable, Sendable, Hashable {
        public var start: Date
        public var end: Date
        public init(start: Date, end: Date) { self.start = start; self.end = end }
    }

    /// What to ask the provider for to download it again after tvOS purges it.
    public struct Source: Codable, Sendable, Hashable {
        public var kind: ContentKind
        public var id: Int
        public var containerExtension: String?
        public var seriesID: Int?
        public init(kind: ContentKind, id: Int, containerExtension: String? = nil, seriesID: Int? = nil) {
            self.kind = kind; self.id = id; self.containerExtension = containerExtension; self.seriesID = seriesID
        }
    }

    public var id: String
    public var kind: Kind
    public var status: Status
    public var title: String
    public var subtitle: String?
    public var channelName: String?
    public var programmeDescription: String?
    public var artworkURL: URL?
    public var fileName: String
    public var fileSize: Int64
    public var duration: Double?
    public var createdAt: Date
    public var completedAt: Date?
    public var source: Source?
    public var gaps: [Gap]
    public var watched: Bool
    public var copiedToMac: Bool
    public var errorMessage: String?

    public init(id: String = UUID().uuidString, kind: Kind, title: String, fileExtension: String, status: Status = .queued) {
        self.id = id
        self.kind = kind
        self.status = status
        self.title = title
        fileName = "\(id).\(fileExtension)"
        fileSize = 0
        createdAt = Date()
        gaps = []
        watched = false
        copiedToMac = false
    }

    public var fileExtension: String { (fileName as NSString).pathExtension }
    public var isPlayable: Bool { status == .complete || (status == .inProgress && kind == .recording) }

    /// Suggested name when saving to the Mac: `Channel - Title - 2026-12-04 20-00.ts`
    public var suggestedFileName: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        let parts = [channelName, title, kind == .recording ? f.string(from: createdAt) : subtitle].compactMap { $0 }.filter { !$0.isEmpty }
        let base = parts.joined(separator: " - ")
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "_")
        return "\(base.isEmpty ? id : base).\(fileExtension)"
    }
}

/// A recording the user has booked from the guide.
public struct ScheduledRecording: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable { case scheduled, recording, done, failed, handedToMac, cancelled }

    public var id: String
    public var streamID: Int
    public var channelName: String
    public var title: String
    public var programmeDescription: String?
    public var artworkURL: URL?
    public var start: Date
    public var end: Date
    public var paddingBefore: TimeInterval
    public var paddingAfter: TimeInterval
    public var state: State
    public var mediaItemID: String?

    public init(id: String = UUID().uuidString, streamID: Int, channelName: String, title: String, programmeDescription: String? = nil,
                artworkURL: URL? = nil, start: Date, end: Date, paddingBefore: TimeInterval, paddingAfter: TimeInterval) {
        self.id = id; self.streamID = streamID; self.channelName = channelName; self.title = title
        self.programmeDescription = programmeDescription; self.artworkURL = artworkURL
        self.start = start; self.end = end; self.paddingBefore = paddingBefore; self.paddingAfter = paddingAfter
        state = .scheduled
    }

    public var effectiveStart: Date { start.addingTimeInterval(-paddingBefore) }
    public var effectiveEnd: Date { end.addingTimeInterval(paddingAfter) }

    public func shouldBeRecording(at date: Date) -> Bool {
        state == .scheduled && effectiveStart <= date && date < effectiveEnd
    }

    public func overlaps(_ other: ScheduledRecording) -> Bool {
        effectiveStart < other.effectiveEnd && other.effectiveStart < effectiveEnd
    }
}

public enum RecordingFileFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case ts, mp4
    public var id: String { rawValue }
    public var label: String { self == .ts ? "MPEG-TS (.ts)" : "MP4 (.mp4)" }
}

/// Settings › Recording and downloads.
public struct RecordingSettings: Codable, Sendable, Equatable {
    public var paddingBeforeMinutes: Int = 2
    public var paddingAfterMinutes: Int = 5
    public var fileFormat: RecordingFileFormat = .ts
    public var simultaneousDownloads: Int = 2
    public var autoClean = AutoCleanPolicy()

    public init() {}

    public static func load(from defaults: UserDefaults = .standard) -> RecordingSettings {
        guard let data = defaults.data(forKey: "tse-s-iptv.recordingSettings"),
              let s = try? JSONDecoder().decode(RecordingSettings.self, from: data) else { return RecordingSettings() }
        return s
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: "tse-s-iptv.recordingSettings") }
    }
}

public struct AutoCleanPolicy: Codable, Sendable, Equatable {
    public var deleteAfterWatching = false
    public var deleteAfterCopiedToMac = false
    /// Keep only the newest N complete items (nil = keep all).
    public var keepNewest: Int?

    public init(deleteAfterWatching: Bool = false, deleteAfterCopiedToMac: Bool = false, keepNewest: Int? = nil) {
        self.deleteAfterWatching = deleteAfterWatching
        self.deleteAfterCopiedToMac = deleteAfterCopiedToMac
        self.keepNewest = keepNewest
    }

    /// The items the policy says to delete. Items still in progress are never touched.
    public func itemsToDelete(from items: [MediaItem]) -> [MediaItem] {
        let complete = items.filter { $0.status == .complete }
        var doomed = Set<String>()
        for item in complete {
            if deleteAfterWatching && item.watched { doomed.insert(item.id) }
            if deleteAfterCopiedToMac && item.copiedToMac { doomed.insert(item.id) }
        }
        if let keepNewest, keepNewest >= 0 {
            let survivors = complete.filter { !doomed.contains($0.id) }.sorted { $0.createdAt > $1.createdAt }
            for item in survivors.dropFirst(keepNewest) { doomed.insert(item.id) }
        }
        return items.filter { doomed.contains($0.id) }
    }
}
