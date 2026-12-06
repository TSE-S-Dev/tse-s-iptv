import Foundation
import Network

/// Something the loopback server can serve: a playlist and its segments, built on demand.
protocol LocalHLSSource: Sendable {
    /// The bytes and MIME type for a file name in this session, or nil for 404.
    func file(named name: String) async throws -> (bytes: [UInt8], type: String)?
}

extension MKVRemuxer: LocalHLSSource {
    func file(named name: String) async throws -> (bytes: [UInt8], type: String)? {
        if name == "index.m3u8" { return (Array(playlist().utf8), "application/vnd.apple.mpegurl") }
        if name == "init.mp4" { return (try await initSegment(), "video/mp4") }
        if name.hasPrefix("seg"), name.hasSuffix(".m4s"), let i = Int(name.dropFirst(3).dropLast(4)) {
            return (try await mediaSegment(i), "video/iso.segment")
        }
        return nil
    }
}

/// Serves HLS to the players on 127.0.0.1: remuxed MKVs, and recordings while they are written.
/// Loopback only: nothing on the network can reach it.
final class LocalHLSServer: @unchecked Sendable {
    static let shared = LocalHLSServer()

    private let queue = DispatchQueue(label: "cloud.thesoftwareengineer.tse-s-iptv.local-hls")
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16?
    private var sessions: [String: any LocalHLSSource] = [:]
    private var waiting: [CheckedContinuation<UInt16, Error>] = []

    /// Starts the listener if needed and returns its port.
    func start() async throws -> UInt16 {
        if let port = lock.withLock({ port }) { return port }
        return try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                if let port { cont.resume(returning: port); return }
                waiting.append(cont)
                guard listener == nil else { return }
                do {
                    let params = NWParameters.tcp
                    params.requiredInterfaceType = .loopback
                    params.allowLocalEndpointReuse = true
                    let l = try NWListener(using: params, on: .any)
                    l.stateUpdateHandler = { [weak self] state in self?.listenerChanged(state) }
                    l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
                    listener = l
                    l.start(queue: queue)
                } catch {
                    let all = waiting; waiting.removeAll()
                    all.forEach { $0.resume(throwing: error) }
                }
            }
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            let p = listener?.port?.rawValue ?? 0
            lock.withLock { port = p }
            let all = waiting; waiting.removeAll()
            all.forEach { $0.resume(returning: p) }
        case .failed(let error):
            listener?.cancel(); listener = nil
            lock.withLock { port = nil }
            let all = waiting; waiting.removeAll()
            all.forEach { $0.resume(throwing: error) }
        default: break
        }
    }

    func register(_ source: any LocalHLSSource) -> String {
        let id = UUID().uuidString
        lock.withLock { sessions[id] = source }
        return id
    }

    func unregister(_ id: String) {
        lock.withLock { _ = sessions.removeValue(forKey: id) }
    }

    // MARK: HTTP

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                self.respond(conn, requestHead: head)
            } else if isComplete || error != nil || buffer.count > 64 * 1024 {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buffer)
            }
        }
    }

    private func respond(_ conn: NWConnection, requestHead: String) {
        let parts = requestHead.split(separator: "\r\n").first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { send(conn, status: 400, body: [], type: "text/plain"); return }
        let method = String(parts[0])
        let path = String(parts[1]).split(separator: "?").first.map(String.init) ?? ""
        let components = path.split(separator: "/").map(String.init)
        guard components.count == 2, let source = lock.withLock({ sessions[components[0]] }) else {
            send(conn, status: 404, body: Array("Not found".utf8), type: "text/plain"); return
        }
        let name = components[1]
        let headOnly = method == "HEAD"
        Task {
            do {
                guard let (body, type) = try await source.file(named: name) else {
                    self.send(conn, status: 404, body: [], type: "text/plain"); return
                }
                self.send(conn, status: 200, body: headOnly ? [] : body, type: type, length: body.count)
            } catch {
                self.send(conn, status: 502, body: Array(error.localizedDescription.utf8), type: "text/plain")
            }
        }
    }

    private func send(_ conn: NWConnection, status: Int, body: [UInt8], type: String, length: Int? = nil) {
        let reason = [200: "OK", 400: "Bad Request", 404: "Not Found", 502: "Bad Gateway"][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(length ?? body.count)\r\n"
            + "Cache-Control: no-cache\r\nConnection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(contentsOf: body)
        conn.send(content: data, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
    }
}

/// A remuxed MKV, ready for AVPlayer. Keep it alive while playing; `close()` when done.
public final class MKVRemuxSession: Sendable {
    public let playlistURL: URL
    public let audioTracks: [MKVAudioTrack]
    public let selectedAudioTrack: Int?
    public let duration: Double
    private let id: String

    fileprivate init(playlistURL: URL, audioTracks: [MKVAudioTrack], selectedAudioTrack: Int?, duration: Double, id: String) {
        self.playlistURL = playlistURL
        self.audioTracks = audioTracks
        self.selectedAudioTrack = selectedAudioTrack
        self.duration = duration
        self.id = id
    }

    public func close() { LocalHLSServer.shared.unregister(id) }
}

/// Native MKV playback without FFmpeg: remux H.264/HEVC + AAC/AC-3/E-AC-3 to HLS for AVPlayer.
public enum MKVRemux {
    /// Reads the file's header and seek index and returns an HLS URL on 127.0.0.1.
    /// Throws `MKVRemuxError` for anything Apple TV can't decode (VP9, AV1, DTS…).
    public static func open(url: URL, headers: [String: String] = [:], audioTrack: Int? = nil) async throws -> MKVRemuxSession {
        let source: ByteSource = url.isFileURL ? FileByteSource(url: url) : HTTPByteSource(url: url, headers: headers)
        let file: MatroskaFile
        do {
            file = try await MatroskaFile.open(source)
        } catch let e as MKVRemuxError {
            throw e
        } catch {
            throw MKVRemuxError.network(error.localizedDescription)
        }
        let remuxer = try MKVRemuxer(file: file, source: source, audioTrack: audioTrack)
        _ = try await remuxer.initSegment()  // fail now, not in the player, if the audio headers are unusable
        let port = try await LocalHLSServer.shared.start()
        let id = LocalHLSServer.shared.register(remuxer)
        return MKVRemuxSession(playlistURL: URL(string: "http://127.0.0.1:\(port)/\(id)/index.m3u8")!,
                               audioTracks: MKVRemuxer.audioTracks(in: file),
                               selectedAudioTrack: remuxer.audio?.number,
                               duration: Double(file.durationNs) / 1e9, id: id)
    }
}
