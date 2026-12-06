import Foundation

/// Random access to the bytes of a remote (or local) file.
protocol ByteSource: Sendable {
    /// Reads up to `count` bytes at `offset`. Fewer bytes (or none) means the end of the file.
    func read(at offset: Int64, count: Int) async throws -> [UInt8]
}

/// HTTP range requests. The provider must support `Range` (Xtream panels serve films with it).
final class HTTPByteSource: ByteSource {
    let url: URL
    let headers: [String: String]
    private let session: URLSession

    init(url: URL, headers: [String: String], session: URLSession = .shared) {
        self.url = url
        self.headers = headers
        self.session = session
    }

    func read(at offset: Int64, count: Int) async throws -> [UInt8] {
        guard count > 0 else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 30)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("bytes=\(offset)-\(offset + Int64(count) - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 206: return [UInt8](data)
        case 416: return []  // past the end
        case 200:
            // The server ignored Range and sent the whole file. Usable only for the very start of small files.
            guard offset == 0 else { throw MKVRemuxError.rangeNotSupported }
            return [UInt8](data.prefix(count))
        default:
            throw MKVRemuxError.network("The server answered \(status)")
        }
    }
}

/// Local files (downloads and recordings).
final class FileByteSource: ByteSource {
    let url: URL
    init(url: URL) { self.url = url }

    func read(at offset: Int64, count: Int) async throws -> [UInt8] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return [UInt8](try handle.read(upToCount: count) ?? Data())
    }
}

/// Sequential reading with a growing buffer, so EBML can be parsed without one request per element.
final class StreamCursor {
    let source: ByteSource
    private(set) var position: Int64
    private var buffer: [UInt8] = []
    private var bufferStart: Int64
    private var atEnd = false
    var chunkSize: Int

    init(source: ByteSource, position: Int64 = 0, chunkSize: Int = 256 * 1024) {
        self.source = source
        self.position = position
        self.bufferStart = position
        self.chunkSize = chunkSize
    }

    private var bufferEnd: Int64 { bufferStart + Int64(buffer.count) }

    func seek(to offset: Int64) {
        if offset < bufferStart || offset > bufferEnd {
            buffer.removeAll(keepingCapacity: true)
            bufferStart = offset
            atEnd = false
        }
        position = offset
    }

    /// Makes sure `count` bytes from the current position are buffered. False at the end of the file.
    @discardableResult
    func ensure(_ count: Int) async throws -> Bool {
        while position + Int64(count) > bufferEnd {
            if atEnd { return false }
            // Drop what has been consumed so long reads don't keep the whole file in memory.
            let consumed = Int(position - bufferStart)
            if consumed > 4 * 1024 * 1024 {
                buffer.removeFirst(consumed)
                bufferStart = position
            }
            let need = Int(position + Int64(count) - bufferEnd)
            let bytes = try await source.read(at: bufferEnd, count: max(need, chunkSize))
            if bytes.isEmpty { atEnd = true; return false }
            if bytes.count < max(need, chunkSize) { atEnd = true }
            buffer.append(contentsOf: bytes)
        }
        return true
    }

    func peekByte() async throws -> UInt8? {
        guard try await ensure(1) else { return nil }
        return buffer[Int(position - bufferStart)]
    }

    func readBytes(_ count: Int) async throws -> [UInt8] {
        guard try await ensure(count) else { throw MKVRemuxError.truncated }
        let i = Int(position - bufferStart)
        position += Int64(count)
        return Array(buffer[i ..< i + count])
    }

    func skip(_ count: Int64) { seek(to: position + count) }

    /// An element ID, including its length marker bits (as written in the Matroska spec, e.g. 0x1F43B675).
    func readID() async throws -> UInt32? {
        guard let first = try await peekByte() else { return nil }
        let length = EBML.vintLength(first)
        guard length >= 1 && length <= 4 else { throw MKVRemuxError.corrupt("bad element ID") }
        let bytes = try await readBytes(length)
        return bytes.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    /// An element size. `nil` means "unknown size" (all value bits set).
    func readSize() async throws -> Int64? {
        guard let first = try await peekByte() else { throw MKVRemuxError.truncated }
        let length = EBML.vintLength(first)
        guard length >= 1 && length <= 8 else { throw MKVRemuxError.corrupt("bad element size") }
        let bytes = try await readBytes(length)
        return EBML.vintValue(bytes)
    }
}
