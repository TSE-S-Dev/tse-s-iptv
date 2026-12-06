import Foundation
import Network
import Observation

/// An Apple TV running TSE-S IPTV with sharing on, found through Bonjour.
public struct ShareEndpoint: Hashable, Sendable, Identifiable, Codable {
    public var id: String { name }
    public var name: String
    public var host: String
    public var port: UInt16
    /// The TV advertises `tls=1` in its Bonjour TXT record when HTTPS is on.
    public var secure: Bool

    public init(name: String, host: String, port: UInt16, secure: Bool = false) {
        self.name = name; self.host = host; self.port = port; self.secure = secure
    }

    public var baseURL: URL {
        let h = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return URL(string: "\(secure ? "https" : "http")://\(h):\(port)")!
    }
}

/// An Apple TV seen through Bonjour, before anything has connected to it.
public struct ShareService: Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    /// `tls=1` in the TXT record.
    public var secure: Bool
    /// The share revision from the TXT record (`ShareAPI.revisionKey`); nil from TV builds that predate it.
    public var revision: String?

    public init(name: String, secure: Bool, revision: String?) {
        self.name = name; self.secure = secure; self.revision = revision
    }
}

/// Finds Apple TVs advertising `_tse-s-iptv._tcp`.
///
/// Browsing never connects to a TV, so it never wakes one: a sleeping Apple TV's Bonjour records (TXT
/// included) are answered by the network's sleep proxy. Only `endpoint(for:)` connects, to learn the address,
/// and callers use it only when they are about to talk to the TV anyway.
@MainActor
@Observable
public final class ShareBrowser {
    public private(set) var services: [ShareService] = []
    /// Called after `services` changes, including when a TV's revision changes.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    private var browser: NWBrowser?
    private var bonjourEndpoints: [String: NWEndpoint] = [:]
    /// Resolved addresses, kept until the service goes away or `forget(_:)` is called.
    private var resolved: [String: ShareEndpoint] = [:]

    public init() {}

    public func start() {
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: ShareAPI.bonjourType, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let found: [(ShareService, NWEndpoint)] = results.compactMap {
                guard case .service(let name, _, _, _) = $0.endpoint else { return nil }
                var secure = false
                var revision: String?
                if case .bonjour(let txt) = $0.metadata {
                    secure = txt["tls"] == "1"
                    revision = txt[ShareAPI.revisionKey]
                }
                return (ShareService(name: name, secure: secure, revision: revision), $0.endpoint)
            }
            Task { @MainActor in self?.update(found) }
        }
        b.start(queue: .main)
        browser = b
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }

    private func update(_ found: [(ShareService, NWEndpoint)]) {
        let next = found.map(\.0).sorted { $0.name < $1.name }
        bonjourEndpoints = Dictionary(found.map { ($0.0.name, $0.1) }, uniquingKeysWith: { a, _ in a })
        for name in resolved.keys where bonjourEndpoints[name] == nil { resolved[name] = nil }
        for s in next { resolved[s.name]?.secure = s.secure }
        guard next != services else { return }
        services = next
        onChange?()
    }

    /// The address already known for a TV, without connecting.
    public func knownEndpoint(for name: String) -> ShareEndpoint? { resolved[name] }

    /// Drops a cached address (for example after a request failed), so the next `endpoint(for:)` looks it up again.
    public func forget(_ name: String) { resolved[name] = nil }

    /// The TV's address. If it isn't known yet, this opens a throwaway connection to learn it, which wakes a
    /// sleeping TV: call it only when about to talk to the TV.
    public func endpoint(for name: String) async -> ShareEndpoint? {
        if let known = resolved[name] { return known }
        guard let endpoint = bonjourEndpoints[name] else { return nil }
        let secure = services.first { $0.name == name }?.secure ?? false
        guard let (host, port) = await Self.resolve(endpoint) else { return nil }
        let result = ShareEndpoint(name: name, host: host, port: port, secure: secure)
        if bonjourEndpoints[name] != nil { resolved[name] = result }
        return result
    }

    private static func resolve(_ endpoint: NWEndpoint) async -> (String, UInt16)? {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let conn = NWConnection(to: endpoint, using: params)
        return await withCheckedContinuation { (cont: CheckedContinuation<(String, UInt16)?, Never>) in
            let once = ResumeOnce(cont)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    var found: (String, UInt16)?
                    if case .hostPort(let host, let port)? = conn.currentPath?.remoteEndpoint {
                        var h = "\(host)"
                        if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
                        found = (h, port.rawValue)
                    }
                    conn.cancel()
                    once.resume(found)
                case .failed, .cancelled:
                    once.resume(nil)
                case .waiting:
                    conn.cancel()
                default:
                    break
                }
            }
            conn.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { conn.cancel() }
        }
    }
}

/// Resumes a continuation exactly once, from whichever state update comes first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private var cont: CheckedContinuation<T, Never>?
    private let lock = NSLock()
    init(_ cont: CheckedContinuation<T, Never>) { self.cont = cont }
    func resume(_ value: T) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(returning: value)
    }
}

public enum ShareClientError: Error, LocalizedError, Sendable, Equatable {
    case http(Int, String?)
    case notPaired
    case certificateChanged
    case insecure
    public var errorDescription: String? {
        switch self {
        case .certificateChanged: return "The Apple TV's HTTPS certificate has changed. Pair again with the PIN."
        case .insecure: return "The Apple TV has turned HTTPS off. Pair again to keep sharing over HTTP."
        case .http(let code, let msg): return msg ?? "The Apple TV answered with HTTP \(code)."
        case .notPaired: return "Pair with the PIN shown on the Apple TV first."
        }
    }
}

/// TSE-S Dock's view of one Apple TV.
public struct ShareClient: Sendable {
    public let baseURL: URL
    public var token: String?
    private let session: URLSession
    private let owner: SessionOwner?
    /// Set for HTTPS: checks (or, with nothing pinned, records) the Apple TV's certificate fingerprint.
    public let pinning: TLSPinning?

    /// - Parameter pinnedFingerprint: for HTTPS, the certificate fingerprint saved when pairing. Leave it
    ///   nil to pair: the fingerprint the TV presents is then in `serverFingerprint`.
    public init(baseURL: URL, token: String? = nil, pinnedFingerprint: String? = nil) {
        self.baseURL = baseURL
        self.token = token
        if baseURL.scheme == "https" {
            let pinning = TLSPinning(pinned: pinnedFingerprint)
            let session = URLSession(configuration: .ephemeral, delegate: pinning, delegateQueue: nil)
            self.pinning = pinning
            self.session = session
            owner = SessionOwner(session)
        } else {
            pinning = nil
            session = .shared
            owner = nil
        }
    }

    /// The certificate fingerprint the Apple TV presented (HTTPS only), to pin after pairing.
    public var serverFingerprint: String? { pinning?.observed }

    private func request(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = 15
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return req
    }

    private func send(_ req: URLRequest) async throws -> Data {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            if pinning?.mismatched == true { throw ShareClientError.certificateChanged }
            throw error
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if code == 401 && req.url?.path != "/api/pair" { throw ShareClientError.notPaired }
            let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw ShareClientError.http(code, msg)
        }
        return data
    }

    public func info() async throws -> ShareAPI.Info {
        try ShareAPI.decoder.decode(ShareAPI.Info.self, from: try await send(request("api/info")))
    }

    /// Pairs permanently and returns the token to store (in the Mac's Keychain).
    public func pair(pin: String, deviceName: String) async throws -> String {
        let body = try JSONEncoder().encode(ShareAPI.PairRequest(pin: pin, deviceName: deviceName))
        return try JSONDecoder().decode(ShareAPI.PairResponse.self, from: try await send(request("api/pair", method: "POST", body: body))).token
    }

    /// Asks the Apple TV to show its PIN on screen. Older TV builds answer 404; callers can ignore that.
    public func showPIN(deviceName: String) async throws {
        let body = try JSONEncoder().encode(ShareAPI.ShowPINRequest(deviceName: deviceName))
        _ = try await send(request("api/pair/show-pin", method: "POST", body: body))
    }

    public func items() async throws -> [ShareAPI.Item] {
        try ShareAPI.decoder.decode(ShareAPI.ItemsResponse.self, from: try await send(request("api/items"))).items
    }

    public func delete(id: String) async throws {
        _ = try await send(request("api/items/\(id)", method: "DELETE"))
    }

    public func markCopied(id: String) async throws {
        _ = try await send(request("api/items/\(id)/copied", method: "POST"))
    }

    public func schedule() async throws -> [ShareAPI.ScheduleJob] {
        try ShareAPI.decoder.decode(ShareAPI.ScheduleResponse.self, from: try await send(request("api/schedule"))).jobs
    }

    public func accept(jobIDs: [String]) async throws {
        let body = try JSONEncoder().encode(ShareAPI.ScheduleAccept(accepted: jobIDs))
        _ = try await send(request("api/schedule", method: "POST", body: body))
    }

    /// The file request, for `ResumableDownload`.
    public func fileRequest(id: String) -> URLRequest {
        var r = request("api/items/\(id)/file")
        r.timeoutInterval = 60
        return r
    }
}

/// Downloads to `<destination>.part`, resuming with a Range request if a partial file exists,
/// then renames it into place. Used by TSE-S Dock's auto-pull.
public final class ResumableDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public typealias Progress = @Sendable (_ received: Int64, _ total: Int64?) -> Void

    private let request: URLRequest
    private let destination: URL
    private let progress: Progress?
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var total: Int64?
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?

    private let pinning: TLSPinning?

    /// - Parameter pinnedFingerprint: for HTTPS, the Apple TV's certificate fingerprint saved when pairing.
    public init(request: URLRequest, destination: URL, pinnedFingerprint: String? = nil, progress: Progress? = nil) {
        self.request = request
        self.destination = destination
        self.progress = progress
        pinning = request.url?.scheme == "https" ? TLSPinning(pinned: pinnedFingerprint) : nil
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (disposition, credential) = pinning?.evaluate(challenge) ?? (.performDefaultHandling, nil)
        completionHandler(disposition, credential)
    }

    public var partURL: URL { destination.appendingPathExtension("part") }

    public func run() async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            let fm = FileManager.default
            try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: partURL.path) { fm.createFile(atPath: partURL.path, contents: nil) }
            received = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
            var req = request
            if received > 0 { req.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
            let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            session = s
            s.dataTask(with: req).resume()
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { completionHandler(.cancel); return }
        do {
            handle = try FileHandle(forWritingTo: partURL)
            switch http.statusCode {
            case 206:
                try handle?.seekToEnd()
                if let range = http.value(forHTTPHeaderField: "Content-Range"), let t = range.split(separator: "/").last {
                    total = Int64(t)
                }
            case 200:
                // Server ignored the range: start again.
                try handle?.truncate(atOffset: 0)
                received = 0
                total = http.expectedContentLength > 0 ? http.expectedContentLength : nil
            case 416:
                // Already complete.
                total = received
                completionHandler(.cancel)
                return
            default:
                completionHandler(.cancel)
                finish(ShareClientError.http(http.statusCode, nil))
                return
            }
            completionHandler(.allow)
        } catch {
            completionHandler(.cancel)
            finish(error)
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle?.write(contentsOf: data)
            received += Int64(data.count)
            progress?(received, total)
        } catch {
            dataTask.cancel()
            finish(error)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        if let error, total != received { finish(error); return }
        if let total, received < total { finish(URLError(.networkConnectionLost)); return }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: partURL, to: destination)
            finish(nil)
        } catch {
            finish(error)
        }
    }

    private func finish(_ error: Error?) {
        session?.finishTasksAndInvalidate()
        session = nil
        guard let c = continuation else { return }
        continuation = nil
        if let error { c.resume(throwing: error) } else { c.resume(returning: destination) }
    }
}

/// Invalidates a delegate-owning URLSession when the last ShareClient copy goes away.
private final class SessionOwner: Sendable {
    let session: URLSession
    init(_ session: URLSession) { self.session = session }
    deinit { session.finishTasksAndInvalidate() }
}
