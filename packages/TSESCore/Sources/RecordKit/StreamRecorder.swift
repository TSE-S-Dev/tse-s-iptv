import Foundation

/// Records a live stream by writing the incoming MPEG-TS bytes straight to disk. No re-encoding, so
/// quality is identical and CPU use is tiny. If the stream drops it reconnects with back-off
/// (1, 2, 5, 10 s, then every 10 s) and continues into the same file, logging the gap.
public final class StreamRecorder: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public enum Event: Sendable {
        case started
        case progress(bytes: Int64)
        case gap(MediaItem.Gap)
        case reconnecting(attempt: Int, delay: TimeInterval)
        case finished(bytes: Int64)
        case failed(String)
    }

    public static let backoff: [TimeInterval] = [1, 2, 5, 10]

    public static func delay(forAttempt attempt: Int) -> TimeInterval {
        backoff[min(max(attempt, 1), backoff.count) - 1]
    }

    public let url: URL
    public let fileURL: URL
    public let endDate: Date?
    private let headers: [String: String]
    private let onEvent: @Sendable (Event) -> Void
    /// Give up after this long without receiving any data (default 10 minutes).
    private let giveUpAfter: TimeInterval

    private let queue = DispatchQueue(label: "cloud.thesoftwareengineer.tse-s-iptv.recorder")
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var bytes: Int64 = 0
    private var attempt = 0
    private var dropStart: Date?
    private var stopped = false
    private var endTimer: DispatchSourceTimer?
    private var lastProgressReport = Date.distantPast

    public init(url: URL, fileURL: URL, endDate: Date?, headers: [String: String] = [:],
                giveUpAfter: TimeInterval = 600, onEvent: @escaping @Sendable (Event) -> Void) {
        self.url = url
        self.fileURL = fileURL
        self.endDate = endDate
        self.headers = headers
        self.giveUpAfter = giveUpAfter
        self.onEvent = onEvent
    }

    public var bytesWritten: Int64 { queue.sync { bytes } }

    public func start() {
        queue.async { [self] in
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    FileManager.default.createFile(atPath: fileURL.path, contents: nil)
                }
                handle = try FileHandle(forWritingTo: fileURL)
                try handle?.seekToEnd()
            } catch {
                onEvent(.failed("Could not create the recording file: \(error.localizedDescription)"))
                return
            }
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.timeoutIntervalForResource = 7 * 24 * 3600
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.urlCache = nil
            let opQueue = OperationQueue()
            opQueue.underlyingQueue = queue
            opQueue.maxConcurrentOperationCount = 1
            session = URLSession(configuration: cfg, delegate: self, delegateQueue: opQueue)
            scheduleEnd()
            onEvent(.started)
            connect()
        }
    }

    /// Stops recording and closes the file.
    public func stop() {
        queue.async { [self] in finish() }
    }

    // MARK: Internals (all on `queue`)

    private func connect() {
        guard !stopped else { return }
        if let endDate, Date() >= endDate { finish(); return }
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        task = session?.dataTask(with: req)
        task?.resume()
    }

    private func scheduleEnd() {
        guard let endDate else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + max(0, endDate.timeIntervalSinceNow))
        t.setEventHandler { [weak self] in self?.finish() }
        t.resume()
        endTimer = t
    }

    private func finish() {
        guard !stopped else { return }
        stopped = true
        endTimer?.cancel()
        task?.cancel()
        session?.invalidateAndCancel()
        if let start = dropStart { onEvent(.gap(.init(start: start, end: Date()))) }
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
        onEvent(.finished(bytes: bytes))
    }

    private func scheduleReconnect() {
        guard !stopped else { return }
        if dropStart == nil { dropStart = Date() }
        if let dropStart, Date().timeIntervalSince(dropStart) > giveUpAfter {
            stopped = true
            endTimer?.cancel()
            session?.invalidateAndCancel()
            try? handle?.close()
            onEvent(.failed("The stream stopped and did not come back."))
            return
        }
        attempt += 1
        // Before any data has arrived, keep trying every 2 s: providers often go on counting a connection
        // that was just closed (for example the player handing its connection to this recording).
        let delay = bytes == 0 ? 2 : Self.delay(forAttempt: attempt)
        onEvent(.reconnecting(attempt: attempt, delay: delay))
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !stopped, let handle else { return }
        if let start = dropStart {
            onEvent(.gap(.init(start: start, end: Date())))
            dropStart = nil
        }
        attempt = 0
        do {
            try handle.write(contentsOf: data)
            bytes += Int64(data.count)
        } catch {
            stopped = true
            onEvent(.failed("Could not write to disk: \(error.localizedDescription)"))
            dataTask.cancel()
            return
        }
        if Date().timeIntervalSince(lastProgressReport) > 1 {
            lastProgressReport = Date()
            onEvent(.progress(bytes: bytes))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !stopped else { return }
        // A live stream should never end on its own; any completion is a drop.
        scheduleReconnect()
    }
}
