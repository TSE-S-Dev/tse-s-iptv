import Foundation
import Observation
import XtreamKit

/// The download queue for films and episodes. Uses a background `URLSession` so downloads continue
/// while the user browses or watches. Supports pause/resume (HTTP range requests), retry and
/// 1–3 simultaneous downloads.
@MainActor
@Observable
public final class DownloadManager {
    public struct Progress: Sendable, Equatable {
        public var received: Int64
        public var expected: Int64
        public var fraction: Double { expected > 0 ? Double(received) / Double(expected) : 0 }
    }

    /// What a film or episode's download is doing, for the indicators on its page.
    public enum State: Equatable, Sendable {
        case queued
        /// The fraction done, or nil while the size isn't known yet.
        case downloading(Double?)
        case paused
        case complete
        case failed
    }

    public private(set) var queue: [String] = []
    public private(set) var progress: [String: Progress] = [:]
    /// The library's downloads by what they are ("movie:123", "series:456"): the item and its status.
    private var bySource: [String: (itemID: String, status: MediaItem.Status)] = [:]
    private var libraryObserver: NSObjectProtocol?
    /// 1 to 3. (Clamped in the setter: assigning to itself in a didSet would recurse forever under @Observable.)
    public var maxConcurrent: Int {
        get { concurrentLimit }
        set { concurrentLimit = min(3, max(1, newValue)); pump() }
    }
    private var concurrentLimit: Int

    public let library: MediaLibrary
    private let defaults: UserDefaults
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var resumeData: [String: Data] = [:]
    private var requests: [String: URLRequest] = [:]
    private var session: URLSession!
    private let delegate: Delegate

    /// Set by the app delegate's `handleEventsForBackgroundURLSession`.
    public var backgroundCompletionHandler: (() -> Void)?

    public init(library: MediaLibrary, identifier: String = "cloud.thesoftwareengineer.tse-s-iptv.downloads", maxConcurrent: Int = 2,
                defaults: UserDefaults = .standard, background: Bool = true) {
        self.library = library
        self.defaults = defaults
        concurrentLimit = min(3, max(1, maxConcurrent))
        delegate = Delegate()
        let cfg = background ? URLSessionConfiguration.background(withIdentifier: identifier) : .default
        cfg.httpMaximumConnectionsPerHost = 3
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        delegate.owner = self
        if let saved = defaults.dictionary(forKey: "tse-s-iptv.downloadRequests") as? [String: String] {
            for (id, url) in saved { if let u = URL(string: url) { requests[id] = URLRequest(url: u) } }
        }
        // The library posts a change after every update, delete and purge: keep the per-film states in step.
        libraryObserver = NotificationCenter.default.addObserver(forName: .mediaLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshStates() }
        }
        Task { await refreshStates() }
        // Reattach to tasks that kept running while the app was suspended.
        session.getAllTasks { [weak self] tasks in
            let running = tasks.compactMap { task -> (String, URLSessionDownloadTask)? in
                guard let d = task as? URLSessionDownloadTask, let id = d.taskDescription else { return nil }
                return (id, d)
            }
            Task { @MainActor [weak self] in
                for (id, task) in running { self?.tasks[id] = task }
            }
        }
    }

    // MARK: Public API

    /// The download of a film (`.movie`) or episode (`.series`, by episode ID), if there is one.
    public func state(_ kind: ContentKind, id: Int) -> State? {
        guard let entry = bySource[Self.key(kind, id)] else { return nil }
        switch entry.status {
        case .queued: return .queued
        case .inProgress:
            let p = progress[entry.itemID]
            return .downloading(p.flatMap { $0.expected > 0 ? $0.fraction : nil })
        case .paused: return .paused
        case .complete: return .complete
        case .failed: return .failed
        case .purged: return nil
        }
    }

    /// Reloads which films and episodes have downloads from the library.
    public func refreshStates() async {
        // When a film was downloaded more than once, the one in progress wins, then a finished one.
        let rank: [MediaItem.Status: Int] = [.inProgress: 5, .queued: 4, .paused: 3, .complete: 2, .failed: 1]
        var map: [String: (itemID: String, status: MediaItem.Status)] = [:]
        for item in await library.all() where item.kind == .download && item.status != .purged {
            guard let source = item.source else { continue }
            let key = Self.key(source.kind, source.id)
            if let current = map[key], rank[current.status, default: 0] >= rank[item.status, default: 0] { continue }
            map[key] = (item.id, item.status)
        }
        bySource = map
    }

    private static func key(_ kind: ContentKind, _ id: Int) -> String { "\(kind.rawValue):\(id)" }

    /// Adds a film to the queue.
    @discardableResult
    public func enqueueFilm(client: XtreamClient, film: VODStream, details: MediaDetails?) async -> MediaItem {
        var item = MediaItem(kind: .download, title: film.name, fileExtension: film.containerExtension)
        item.programmeDescription = details?.plot
        item.artworkURL = details?.posterURL ?? film.posterURL
        item.duration = details?.durationSeconds.map(Double.init)
        item.source = .init(kind: .movie, id: film.id, containerExtension: film.containerExtension)
        return await enqueue(item, url: client.urls.movie(streamID: film.id, containerExtension: film.containerExtension),
                             headers: client.streamHeaders)
    }

    /// Adds an episode to the queue.
    @discardableResult
    public func enqueueEpisode(client: XtreamClient, episode: Episode, seriesName: String, seriesID: Int, artwork: URL?) async -> MediaItem {
        var item = MediaItem(kind: .download, title: seriesName, fileExtension: episode.containerExtension)
        item.subtitle = String(format: "S%02dE%02d · %@", episode.season, episode.episodeNumber, episode.title)
        item.programmeDescription = episode.plot
        item.artworkURL = episode.imageURL ?? artwork
        item.duration = episode.durationSeconds.map(Double.init)
        item.source = .init(kind: .series, id: episode.id, containerExtension: episode.containerExtension, seriesID: seriesID)
        return await enqueue(item, url: client.urls.episode(id: episode.id, containerExtension: episode.containerExtension),
                             headers: client.streamHeaders)
    }

    /// Re-downloads an item that tvOS purged.
    public func redownload(_ item: MediaItem, client: XtreamClient) async {
        guard let source = item.source, let ext = source.containerExtension else { return }
        let url = source.kind == .movie
            ? client.urls.movie(streamID: source.id, containerExtension: ext)
            : client.urls.episode(id: source.id, containerExtension: ext)
        var copy = item
        copy.status = .queued
        _ = await enqueue(copy, url: url, headers: client.streamHeaders)
    }

    public func pause(_ id: String) {
        guard let task = tasks[id] else { return }
        task.cancel { [weak self] data in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tasks[id] = nil
                if let data { self.resumeData[id] = data }
                await self.library.update(id: id) { $0.status = .paused }
                self.pump()
            }
        }
    }

    public func resume(_ id: String) {
        Task {
            await library.update(id: id) { $0.status = .queued }
            if !queue.contains(id) { queue.append(id) }
            pump()
        }
    }

    public func retry(_ id: String) { resumeData[id] = nil; resume(id) }

    public func cancel(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        queue.removeAll { $0 == id }
        resumeData[id] = nil
        requests[id] = nil
        progress[id] = nil
        persistRequests()
        Task { await library.delete(id: id); pump() }
    }

    public var activeCount: Int { tasks.count }

    // MARK: Queue

    private func enqueue(_ item: MediaItem, url: URL, headers: [String: String]) async -> MediaItem {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        requests[item.id] = req
        persistRequests()
        await library.upsert(item)
        queue.append(item.id)
        pump()
        return item
    }

    private func pump() {
        while tasks.count < maxConcurrent, let next = queue.first {
            queue.removeFirst()
            guard let req = requests[next] else { continue }
            let task: URLSessionDownloadTask
            if let data = resumeData.removeValue(forKey: next) {
                task = session.downloadTask(withResumeData: data)
            } else {
                task = session.downloadTask(with: req)
            }
            task.taskDescription = next
            tasks[next] = task
            task.resume()
            Task { await library.update(id: next) { $0.status = .inProgress } }
        }
    }

    private func persistRequests() {
        defaults.set(requests.compactMapValues { $0.url?.absoluteString }, forKey: "tse-s-iptv.downloadRequests")
    }

    // MARK: Delegate callbacks (main actor)

    fileprivate func didWrite(id: String, received: Int64, expected: Int64) {
        progress[id] = Progress(received: received, expected: expected)
    }

    fileprivate func didFinish(id: String, movedTo temp: URL?, error: String?, resumeData data: Data?) {
        tasks[id] = nil
        if let data { resumeData[id] = data }
        let library = self.library
        Task {
            if let temp, let item = await library.item(id: id) {
                let dest = library.fileURL(for: item)
                try? FileManager.default.removeItem(at: dest)
                do {
                    try FileManager.default.moveItem(at: temp, to: dest)
                    let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
                    await library.update(id: id) {
                        $0.status = .complete; $0.fileSize = size; $0.completedAt = Date(); $0.errorMessage = nil
                    }
                    self.requests[id] = nil
                    self.progress[id] = nil
                    self.persistRequests()
                } catch {
                    await library.update(id: id) { $0.status = .failed; $0.errorMessage = error.localizedDescription }
                }
            } else if let error {
                await library.update(id: id) { $0.status = data != nil ? .paused : .failed; $0.errorMessage = error }
            }
            self.pump()
        }
    }

    fileprivate func backgroundEventsFinished() {
        backgroundCompletionHandler?()
        backgroundCompletionHandler = nil
    }

    /// Bridges URLSession's delegate queue to the main actor. The temp file must be moved before
    /// `didFinishDownloadingTo` returns, so it is first moved to a holding place synchronously.
    final class Delegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        weak var owner: DownloadManager?

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard let id = downloadTask.taskDescription else { return }
            Task { @MainActor [weak self] in self?.owner?.didWrite(id: id, received: totalBytesWritten, expected: totalBytesExpectedToWrite) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard let id = downloadTask.taskDescription else { return }
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                Task { @MainActor [weak self] in self?.owner?.didFinish(id: id, movedTo: nil, error: "HTTP \(http.statusCode)", resumeData: nil) }
                return
            }
            let holding = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(id)")
            try? FileManager.default.removeItem(at: holding)
            let moved = (try? FileManager.default.moveItem(at: location, to: holding)) != nil
            Task { @MainActor [weak self] in
                self?.owner?.didFinish(id: id, movedTo: moved ? holding : nil, error: moved ? nil : "Could not save the file", resumeData: nil)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error, let id = task.taskDescription else { return }
            let nsError = error as NSError
            if nsError.code == NSURLErrorCancelled && nsError.userInfo[NSURLSessionDownloadTaskResumeData] == nil { return }
            let data = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            let message = error.localizedDescription
            Task { @MainActor [weak self] in self?.owner?.didFinish(id: id, movedTo: nil, error: message, resumeData: data) }
        }

        func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
            Task { @MainActor [weak self] in self?.owner?.backgroundEventsFinished() }
        }
    }
}
