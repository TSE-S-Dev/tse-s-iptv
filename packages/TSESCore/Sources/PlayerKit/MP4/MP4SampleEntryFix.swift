import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Some providers' MP4 films label their HEVC video "hev1" (or Dolby Vision "dvhe"). Apple's player refuses
/// those labels and plays only the sound over black, though the picture itself is fine and the same data
/// labelled "hvc1"/"dvh1" plays (including Dolby Vision profile 8). `MP4SampleEntryFix` finds where those
/// four bytes sit in the file's index, and `PatchingResourceLoader` serves the film to the player with them
/// changed, fetching everything else from the provider as it is.
enum MP4SampleEntryFix {
    struct Patch: Sendable {
        var length: Int64
        /// File offset → the four bytes to put there.
        var replacements: [Int64: [UInt8]]
    }

    static let swaps: [String: String] = ["hev1": "hvc1", "dvhe": "dvh1"]

    /// Reads only box headers and the sample descriptions. Nil when there's nothing to change.
    static func scan(source: ByteSource, length: Int64) async throws -> Patch? {
        let cursor = StreamCursor(source: source, chunkSize: 64 * 1024)
        var replacements: [Int64: [UInt8]] = [:]
        try await walk(cursor, from: 0, to: length, depth: 0, into: &replacements)
        return replacements.isEmpty ? nil : Patch(length: length, replacements: replacements)
    }

    private static let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl"]

    private static func walk(_ c: StreamCursor, from start: Int64, to end: Int64, depth: Int,
                             into out: inout [Int64: [UInt8]]) async throws {
        var offset = start
        var boxes = 0
        while offset + 8 <= end, boxes < 200 {
            boxes += 1
            c.seek(to: offset)
            let head = try await c.readBytes(8)
            var size = Int64(UInt32(bigEndian: head[0..<4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
            let type = String(bytes: head[4..<8], encoding: .ascii) ?? ""
            var headerSize: Int64 = 8
            if size == 1 {
                let big = try await c.readBytes(8)
                size = Int64(bitPattern: big.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.bigEndian)
                headerSize = 16
            } else if size == 0 {
                size = end - offset
            }
            guard size >= headerSize else { return }
            if containers.contains(type) {
                try await walk(c, from: offset + headerSize, to: offset + size, depth: depth + 1, into: &out)
                if type == "moov" { return }  // one moov per file: done
            } else if type == "stsd" {
                // Full box (version and flags), entry count, then sample entries: size then type.
                var entry = offset + headerSize + 8
                c.seek(to: offset + headerSize + 4)
                let countBytes = try await c.readBytes(4)
                let count = Int(UInt32(bigEndian: countBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
                for _ in 0..<min(count, 8) where entry + 8 <= offset + size {
                    c.seek(to: entry)
                    let e = try await c.readBytes(8)
                    let entrySize = Int64(UInt32(bigEndian: e[0..<4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
                    let entryType = String(bytes: e[4..<8], encoding: .ascii) ?? ""
                    if let swap = swaps[entryType] { out[entry + 4] = Array(swap.utf8) }
                    guard entrySize >= 8 else { break }
                    entry += entrySize
                }
            }
            offset += size
        }
    }
}

/// Serves a film to AVPlayer through a custom URL scheme, changing a few bytes on the way (see
/// `MP4SampleEntryFix`). Range requests go to the provider (or the local file) as they come.
final class PatchingResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    static let scheme = "tses-patched"

    let source: URL
    let headers: [String: String]
    let patch: MP4SampleEntryFix.Patch
    let queue = DispatchQueue(label: "PatchingResourceLoader")
    private lazy var session: URLSession = {
        let ops = OperationQueue()
        ops.underlyingQueue = queue
        ops.maxConcurrentOperationCount = 1
        return URLSession(configuration: .default, delegate: self, delegateQueue: ops)
    }()
    /// Per running provider request: the player's request and the file offset of the next byte to arrive.
    private var running: [Int: (request: AVAssetResourceLoadingRequest, next: Int64)] = [:]

    init(source: URL, headers: [String: String], patch: MP4SampleEntryFix.Patch) {
        self.source = source
        self.headers = headers
        self.patch = patch
    }

    /// The URL to give AVURLAsset: the film's own URL with the scheme swapped, so the player asks us for it.
    var assetURL: URL {
        var c = URLComponents(url: source, resolvingAgainstBaseURL: false)!
        c.scheme = Self.scheme
        return c.url!
    }

    func makeAsset() -> AVURLAsset {
        let asset = AVURLAsset(url: assetURL)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func close() {
        queue.async { [self] in
            session.invalidateAndCancel()
            running.removeAll()
        }
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = UTType.mpeg4Movie.identifier
            info.contentLength = patch.length
            info.isByteRangeAccessSupported = true
        }
        guard let data = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }
        let start = data.currentOffset != 0 ? data.currentOffset : data.requestedOffset
        let end = data.requestsAllDataToEndOfResource ? patch.length : min(patch.length, data.requestedOffset + Int64(data.requestedLength))
        guard end > start else {
            loadingRequest.finishLoading()
            return true
        }
        if source.isFileURL {
            serveFile(loadingRequest, from: start, to: end)
        } else {
            var request = URLRequest(url: source, timeoutInterval: 30)
            headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
            request.setValue("bytes=\(start)-\(end - 1)", forHTTPHeaderField: "Range")
            let task = session.dataTask(with: request)
            running[task.taskIdentifier] = (loadingRequest, start)
            task.resume()
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        for (id, r) in running where r.request === loadingRequest {
            running[id] = nil
            session.getAllTasks { tasks in tasks.first { $0.taskIdentifier == id }?.cancel() }
        }
    }

    // MARK: URLSessionDataDelegate (on `queue`)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 206, let r = running[dataTask.taskIdentifier], !(status == 200 && r.next == 0) {
            running[dataTask.taskIdentifier] = nil
            r.request.finishLoading(with: MKVRemuxError.network("The server answered \(status)"))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard var r = running[dataTask.taskIdentifier] else { return }
        r.request.dataRequest?.respond(with: patched(data, at: r.next))
        r.next += Int64(data.count)
        running[dataTask.taskIdentifier] = r
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let r = running.removeValue(forKey: task.taskIdentifier) else { return }
        if let error, (error as NSError).code != NSURLErrorCancelled {
            r.request.finishLoading(with: error)
        } else {
            r.request.finishLoading()
        }
    }

    // MARK: Patching

    private func patched(_ data: Data, at offset: Int64) -> Data {
        let end = offset + Int64(data.count)
        var out = data
        for (at, bytes) in patch.replacements where at < end && at + Int64(bytes.count) > offset {
            for (i, b) in bytes.enumerated() {
                let pos = at + Int64(i)
                if pos >= offset && pos < end { out[out.startIndex + Int(pos - offset)] = b }
            }
        }
        return out
    }

    private func serveFile(_ request: AVAssetResourceLoadingRequest, from start: Int64, to end: Int64) {
        do {
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(start))
            var at = start
            while at < end, !request.isCancelled {
                let n = Int(min(1 << 20, end - at))
                guard let chunk = try handle.read(upToCount: n), !chunk.isEmpty else { break }
                request.dataRequest?.respond(with: patched(chunk, at: at))
                at += Int64(chunk.count)
            }
            request.finishLoading()
        } catch {
            request.finishLoading(with: error)
        }
    }
}

extension MP4SampleEntryFix {
    /// The film's length: from the file, or from the provider's answer to a one-byte range request.
    static func length(of url: URL, headers: [String: String]) async throws -> Int64? {
        if url.isFileURL {
            return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              let range = http.value(forHTTPHeaderField: "Content-Range"),
              let total = range.split(separator: "/").last.flatMap({ Int64($0) }) else { return nil }
        return total
    }

    /// For a film AVPlayer would otherwise show black: an asset with the labels fixed, or nil to play as is.
    static func fixedAsset(for url: URL, headers: [String: String]) async -> (AVURLAsset, PatchingResourceLoader)? {
        guard let length = try? await length(of: url, headers: headers), length > 0 else { return nil }
        let source: ByteSource = url.isFileURL ? FileByteSource(url: url) : HTTPByteSource(url: url, headers: headers)
        guard let patch = try? await scan(source: source, length: length) else { return nil }
        let loader = PatchingResourceLoader(source: url, headers: headers, patch: patch)
        return (loader.makeAsset(), loader)
    }
}
