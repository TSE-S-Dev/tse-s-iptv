import Foundation
import Testing
@testable import RecordKit
import XtreamKit

func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tse-s-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func item(_ title: String, ageHours: Double, watched: Bool = false, copied: Bool = false, status: MediaItem.Status = .complete) -> MediaItem {
    var i = MediaItem(kind: .recording, title: title, fileExtension: "ts", status: status)
    i.createdAt = Date().addingTimeInterval(-ageHours * 3600)
    i.watched = watched
    i.copiedToMac = copied
    return i
}

@Suite("Recording rules")
struct RecordingRulesTests {
    @Test func reconnectBackoff() {
        #expect((1...6).map(StreamRecorder.delay(forAttempt:)) == [1, 2, 5, 10, 10, 10])
    }

    @Test func schedulePadding() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let s = ScheduledRecording(streamID: 1, channelName: "C", title: "T", start: start, end: start.addingTimeInterval(3600),
                                   paddingBefore: 120, paddingAfter: 300)
        #expect(s.effectiveStart == start.addingTimeInterval(-120))
        #expect(s.effectiveEnd == start.addingTimeInterval(3900))
        #expect(s.shouldBeRecording(at: start.addingTimeInterval(-60)))
        #expect(!s.shouldBeRecording(at: start.addingTimeInterval(-180)))
        #expect(s.shouldBeRecording(at: start.addingTimeInterval(3800)))
        let other = ScheduledRecording(streamID: 2, channelName: "D", title: "U", start: start.addingTimeInterval(3700),
                                       end: start.addingTimeInterval(7200), paddingBefore: 120, paddingAfter: 0)
        #expect(s.overlaps(other), "padding makes back-to-back programmes overlap")
    }

    @Test func autoClean() {
        let items = [
            item("watched", ageHours: 1, watched: true),
            item("copied", ageHours: 2, copied: true),
            item("new", ageHours: 3),
            item("old", ageHours: 10),
            item("oldest", ageHours: 20),
            item("recording now", ageHours: 0, status: .inProgress),
        ]
        #expect(AutoCleanPolicy().itemsToDelete(from: items).isEmpty)
        #expect(AutoCleanPolicy(deleteAfterWatching: true).itemsToDelete(from: items).map(\.title) == ["watched"])
        #expect(Set(AutoCleanPolicy(deleteAfterWatching: true, deleteAfterCopiedToMac: true).itemsToDelete(from: items).map(\.title))
                == ["watched", "copied"])
        let keep2 = AutoCleanPolicy(keepNewest: 2).itemsToDelete(from: items).map(\.title)
        #expect(Set(keep2) == ["new", "old", "oldest"], "keeps the 2 newest complete items; in-progress untouched")
    }

    @Test func suggestedFileName() {
        var i = MediaItem(kind: .recording, title: "News: Tonight / Special", fileExtension: "ts")
        i.channelName = "BBC One"
        i.createdAt = Date(timeIntervalSince1970: 0)
        #expect(i.suggestedFileName.hasPrefix("BBC One - News_ Tonight _ Special - "))
        #expect(i.suggestedFileName.hasSuffix(".ts"))
    }
}

@Suite("Media library")
struct MediaLibraryTests {
    @Test func persistsAndDetectsPurgedFiles() async throws {
        let root = tempDir()
        let index = FileIndexStore(url: root.appendingPathComponent("index.json"))
        let lib = MediaLibrary(root: root, index: index)
        var a = MediaItem(kind: .download, title: "A", fileExtension: "mp4", status: .complete)
        a.fileSize = 4
        await lib.upsert(a)
        try Data("abcd".utf8).write(to: lib.fileURL(for: a))
        #expect(await lib.all().first?.status == .complete)
        #expect(await lib.usedBytes().downloads == 4)

        // tvOS purges the file: the item stays, marked purged, so the app can offer to download it again.
        try FileManager.default.removeItem(at: lib.fileURL(for: a))
        let reopened = MediaLibrary(root: root, index: index)
        #expect(await reopened.all().first?.status == .purged)

        await reopened.delete(id: a.id)
        #expect(await reopened.all().isEmpty)
    }

    /// A paused download has no file yet: opening the Library must not mark it purged.
    @Test func pausedDownloadStaysPaused() async {
        let root = tempDir()
        let lib = MediaLibrary(root: root, index: FileIndexStore(url: root.appendingPathComponent("i.json")))
        let a = MediaItem(kind: .download, title: "Half", fileExtension: "mp4", status: .paused)
        await lib.upsert(a)
        #expect(await lib.all().first?.status == .paused)
    }

    @Test func freeSpaceKeepsEntry() async throws {
        let root = tempDir()
        let lib = MediaLibrary(root: root, index: FileIndexStore(url: root.appendingPathComponent("i.json")))
        let a = MediaItem(kind: .recording, title: "R", fileExtension: "ts", status: .complete)
        await lib.upsert(a)
        try Data("x".utf8).write(to: lib.fileURL(for: a))
        await lib.freeSpace(id: a.id)
        #expect(!FileManager.default.fileExists(atPath: lib.fileURL(for: a).path))
        #expect(await lib.item(id: a.id)?.status == .purged)
    }
}

/// Runs only when the Docker test server is up: `TSES_TEST_SERVER=http://localhost:8080 swift test`.
@Suite("Recorder against the test server", .enabled(if: ProcessInfo.processInfo.environment["TSES_TEST_SERVER"] != nil))
struct RecorderIntegrationTests {
    @Test(.timeLimit(.minutes(1))) func recordsLiveTSForAFewSeconds() async throws {
        let base = try #require(ProcessInfo.processInfo.environment["TSES_TEST_SERVER"])
        let url = try #require(URL(string: "\(base)/live/demo/demo/201.ts"))
        let file = tempDir().appendingPathComponent("rec.ts")
        let finished = AsyncStream<Int64>.makeStream()
        let recorder = StreamRecorder(url: url, fileURL: file, endDate: Date().addingTimeInterval(4)) { event in
            if case .finished(let bytes) = event { finished.continuation.yield(bytes); finished.continuation.finish() }
        }
        recorder.start()
        var bytes: Int64 = 0
        for await b in finished.stream { bytes = b }
        #expect(bytes > 188 * 100)
        let head = try FileHandle(forReadingFrom: file).read(upToCount: 1)
        #expect(head?.first == 0x47, "MPEG-TS sync byte, bytes written unchanged")
    }
}

@Suite("Download manager")
@MainActor
struct DownloadManagerTests {
    /// Settings › Recording › Simultaneous downloads: changing it used to crash (the setter recursed).
    @Test func changingSimultaneousDownloads() {
        let root = tempDir()
        let lib = MediaLibrary(root: root, index: FileIndexStore(url: root.appendingPathComponent("i.json")))
        let manager = DownloadManager(library: lib, identifier: "test.\(UUID().uuidString)", maxConcurrent: 2,
                                      defaults: UserDefaults(suiteName: UUID().uuidString)!, background: false)
        for n in [1, 3, 2] {
            manager.maxConcurrent = n
            #expect(manager.maxConcurrent == n)
        }
        manager.maxConcurrent = 7
        #expect(manager.maxConcurrent == 3, "at most 3")
        manager.maxConcurrent = 0
        #expect(manager.maxConcurrent == 1, "at least 1")
    }

    /// The film and episode pages show each download's state, found by what was downloaded.
    @Test func statesByFilmAndEpisode() async {
        let root = tempDir()
        let lib = MediaLibrary(root: root, index: FileIndexStore(url: root.appendingPathComponent("i.json")))
        var film = MediaItem(kind: .download, title: "Film", fileExtension: "mp4", status: .complete)
        film.source = .init(kind: .movie, id: 12)
        var episode = MediaItem(kind: .download, title: "Show", fileExtension: "mkv", status: .queued)
        episode.source = .init(kind: .series, id: 34, seriesID: 3)
        await lib.upsert(film)
        await lib.upsert(episode)
        try? Data("x".utf8).write(to: lib.fileURL(for: film))  // a finished download without its file counts as purged
        let manager = DownloadManager(library: lib, identifier: "test.\(UUID().uuidString)",
                                      defaults: UserDefaults(suiteName: UUID().uuidString)!, background: false)
        await manager.refreshStates()
        #expect(manager.state(.movie, id: 12) == .complete)
        #expect(manager.state(.series, id: 34) == .queued)
        #expect(manager.state(.movie, id: 34) == nil, "a film and an episode with the same ID are different")
        await lib.delete(id: film.id)
        await manager.refreshStates()
        #expect(manager.state(.movie, id: 12) == nil, "deleted from the Library")
    }
}
