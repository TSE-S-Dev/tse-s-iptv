import Foundation
import Network
import RecordKit

/// What the server shares. The app supplies it; the server never touches the catalogue or credentials.
public protocol ShareDataSource: Sendable {
    func items() async -> [MediaItem]
    func item(id: String) async -> MediaItem?
    func fileURL(for item: MediaItem) -> URL
    func delete(id: String) async
    /// TSE-S Dock copied the item: the Apple TV may free the space (per the auto-clean setting).
    func copiedToMac(id: String) async
    func scheduleJobs() async -> [ShareAPI.ScheduleJob]
    func acceptSchedule(ids: [String]) async
}

/// The Apple TV's small web server: a browser page plus a JSON API, on the home network only.
///
/// Routes: `GET /`, `GET /api/info`, `POST /api/pair`, `GET /api/items`, `GET /api/items/{id}/file` (Range),
/// `DELETE /api/items/{id}`, `POST /api/items/{id}/copied`, `GET|POST /api/schedule`.
public final class ShareServer: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    public let pairing: PairingManager
    private let dataSource: ShareDataSource
    private let queue = DispatchQueue(label: "cloud.thesoftwareengineer.tse-s-iptv.share-server")
    private var listener: NWListener?
    private var idleTimer: DispatchSourceTimer?
    private var idleTimeout: TimeInterval?
    private var serviceName = "TSE-S IPTV"
    private var isTLS = false
    /// Last revision advertised in the TXT record (see `ShareAPI.revision`). Read and written on `queue`.
    private var revision: String?
    private var revisionTimer: DispatchSourceTimer?
    /// How often the server re-checks its content for changes. Local only: it sends nothing on the network
    /// unless the revision changed.
    static let revisionCheckInterval: TimeInterval = 15
    private let pageHTML: String

    /// Called on an arbitrary queue.
    public var onStateChange: (@Sendable (State) -> Void)?
    /// Called when the auto-off timer stops the server.
    public var onAutoOff: (@Sendable () -> Void)?
    /// Called when a Mac asks to see the PIN (with the Mac's name). The app decides whether to show it.
    public var onShowPIN: (@Sendable (String) -> Void)?

    public private(set) var state: State = .stopped {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    public init(dataSource: ShareDataSource, pairing: PairingManager) {
        self.dataSource = dataSource
        self.pairing = pairing
        if let url = Bundle.module.url(forResource: "index", withExtension: "html"),
           let html = try? String(contentsOf: url, encoding: .utf8) {
            pageHTML = html
        } else {
            pageHTML = "<!doctype html><title>TSE-S IPTV</title><p>Page missing from the app bundle.</p>"
        }
    }

    /// Starts listening and advertising `_tse-s-iptv._tcp` over Bonjour.
    /// - Parameter idleTimeout: stop after this long without requests (30 min, 2 h, or nil for always on).
    public func start(port: UInt16 = ShareAPI.defaultPort, name: String, idleTimeout: TimeInterval?, tls: NWProtocolTLS.Options? = nil) {
        queue.async { [self] in
            stopLocked()
            state = .starting
            serviceName = name
            isTLS = tls != nil
            revision = nil
            self.idleTimeout = idleTimeout
            do {
                let tcp = NWProtocolTCP.Options()
                let params = NWParameters(tls: tls, tcp: tcp)
                params.allowLocalEndpointReuse = true
                // Our own isLocal check filters peers; acceptLocalOnly drops loopback in the tvOS simulator.
                let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port) ?? .any)
                listener.service = makeService()
                listener.stateUpdateHandler = { [weak self] st in
                    guard let self else { return }
                    switch st {
                    case .ready: self.state = .running(port: listener.port?.rawValue ?? port)
                    case .failed(let e): self.state = .failed(e.localizedDescription); self.stopLocked()
                    case .cancelled: self.state = .stopped
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
                listener.start(queue: queue)
                self.listener = listener
                resetIdleTimer()
                startRevisionChecks()
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    public func stop() {
        queue.async { [self] in stopLocked(); state = .stopped }
    }

    private func stopLocked() {
        idleTimer?.cancel()
        idleTimer = nil
        revisionTimer?.cancel()
        revisionTimer = nil
        listener?.cancel()
        listener = nil
    }

    // MARK: Revision

    private func makeService() -> NWListener.Service {
        var txt = ["v": String(ShareAPI.version), "app": "TSE-S IPTV", "tls": isTLS ? "1" : "0"]
        if let revision { txt[ShareAPI.revisionKey] = revision }
        return NWListener.Service(name: serviceName, type: ShareAPI.bonjourType, domain: nil, txtRecord: NWTXTRecord(txt))
    }

    private func currentRevision() async -> String {
        ShareAPI.revision(items: await dataSource.items(), jobs: await dataSource.scheduleJobs())
    }

    /// Re-checks the shared content and, if it changed, updates the advertised revision. The app can call this
    /// after it adds or finishes a recording; the server also checks every `revisionCheckInterval` seconds and
    /// after every change a Mac makes.
    public func refreshRevision() {
        Task { [self] in
            let rev = await currentRevision()
            queue.async { [self] in
                guard let listener, rev != revision else { return }
                revision = rev
                listener.service = makeService()
            }
        }
    }

    private func startRevisionChecks() {
        revisionTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: Self.revisionCheckInterval, leeway: .seconds(2))
        t.setEventHandler { [weak self] in self?.refreshRevision() }
        t.resume()
        revisionTimer = t
    }

    private func resetIdleTimer() {
        idleTimer?.cancel()
        guard let idleTimeout else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + idleTimeout)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.stopLocked()
            self.state = .stopped
            self.onAutoOff?()
        }
        t.resume()
        idleTimer = t
    }

    // MARK: Connections

    private func accept(_ conn: NWConnection) {
        guard Self.isLocal(conn.endpoint) else {
            conn.cancel()
            return
        }
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        if case .hostPort(let host, _) = endpoint {
            switch host {
            case .ipv4(let a): return LocalNetworkPolicy.isLocal("\(a)")
            case .ipv6(let a): return LocalNetworkPolicy.isLocal("\(a)")
            case .name(let n, _): return LocalNetworkPolicy.isLocal(n)
            @unknown default: return false
            }
        }
        return false
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch HTTPParser.parse(buffer) {
            case .incomplete:
                if isComplete || error != nil { conn.cancel() } else { self.receive(conn, buffer: buffer) }
            case .invalid:
                self.send(.error(400, "Bad request"), on: conn, headOnly: false)
            case .complete(let request, _):
                self.resetIdleTimer()
                Task {
                    let response = await self.route(request)
                    self.queue.async { self.send(response, on: conn, headOnly: request.method == "HEAD") }
                }
            }
        }
    }

    private func send(_ response: HTTPResponse, on conn: NWConnection, headOnly: Bool) {
        conn.send(content: response.head(), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, !headOnly else { conn.cancel(); return }
            switch response.body {
            case .data(let d):
                conn.send(content: d, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
            case .file(let url, let range, let size):
                guard let fh = try? FileHandle(forReadingFrom: url) else { conn.cancel(); return }
                let start = range?.start ?? 0
                let length = range?.length ?? size
                try? fh.seek(toOffset: UInt64(start))
                self.streamFile(fh, remaining: length, on: conn)
            }
        })
    }

    /// Sends the file in 256 KB chunks, waiting for each to be processed (natural back-pressure).
    private func streamFile(_ fh: FileHandle, remaining: Int64, on conn: NWConnection) {
        guard remaining > 0 else {
            try? fh.close()
            conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
            return
        }
        let chunk = (try? fh.read(upToCount: Int(min(remaining, 256 * 1024)))) ?? Data()
        guard !chunk.isEmpty else { try? fh.close(); conn.cancel(); return }
        conn.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard error == nil else { try? fh.close(); conn.cancel(); return }
            self?.streamFile(fh, remaining: remaining - Int64(chunk.count), on: conn)
        })
    }

    // MARK: Routing

    func route(_ req: HTTPRequest) async -> HTTPResponse {
        let parts = req.pathComponents
        let token = req.header("authorization").flatMap { $0.lowercased().hasPrefix("bearer ") ? String($0.dropFirst(7)) : nil }
            ?? req.cookies[ShareAPI.cookieName]
        let authed = pairing.isValid(token: token)

        switch (req.method, parts) {
        case ("GET", []), ("HEAD", []), ("GET", ["index.html"]):
            return .html(pageHTML)

        case ("GET", ["api", "info"]):
            return .json(ShareAPI.Info(name: serviceName, rev: await currentRevision()))

        case ("POST", ["api", "pair"]):
            guard let body = try? JSONDecoder().decode(ShareAPI.PairRequest.self, from: req.body) else {
                return .error(400, "Send {\"pin\": \"123456\"}")
            }
            switch pairing.pair(pin: body.pin, persistentDeviceName: body.deviceName) {
            case .token(let t):
                let cookie = "\(ShareAPI.cookieName)=\(t); Path=/; HttpOnly; SameSite=Strict; Max-Age=\(Int(PairingManager.sessionLifetime))\(isTLS ? "; Secure" : "")"
                return .json(ShareAPI.PairResponse(token: t), extraHeaders: body.deviceName == nil ? [("Set-Cookie", cookie)] : [])
            case .wrongPIN(let remaining):
                return .json(["error": "Wrong PIN", "remainingTries": String(remaining)], status: 401)
            case .locked(let until):
                let secs = max(1, Int(until.timeIntervalSinceNow))
                return .json(["error": "Too many wrong PINs. Try again in \(secs / 60 + 1) minutes."], status: 423,
                             extraHeaders: [("Retry-After", String(secs))])
            }

        case ("POST", ["api", "pair", "show-pin"]):
            // Only puts the PIN on the TV screen, which someone in the room can already see.
            let name = (try? JSONDecoder().decode(ShareAPI.ShowPINRequest.self, from: req.body))?.deviceName ?? "A Mac"
            onShowPIN?(String(name.prefix(60)))
            return .json(["status": "shown"], status: 202)

        default:
            break
        }

        guard authed else { return .error(401, "Pair with the PIN shown on the Apple TV first") }

        let m = req.method
        // /api/items/{id}[/file|/copied]
        let itemID: String? = parts.count >= 3 && parts[0] == "api" && parts[1] == "items" ? parts[2] : nil
        let itemAction: String? = parts.count == 4 ? parts[3] : nil

        if m == "GET" && parts == ["api", "items"] {
            let items = await dataSource.items().filter { $0.status == .complete || $0.status == .inProgress }
            return .json(ShareAPI.ItemsResponse(items: items.map(ShareAPI.Item.init)))
        }

        if let id = itemID, itemAction == "file", m == "GET" || m == "HEAD" {
            return await fileResponse(id: id, req: req)
        }

        if let id = itemID, parts.count == 3, m == "DELETE" {
            await dataSource.delete(id: id)
            refreshRevision()
            return HTTPResponse(status: 204)
        }

        if let id = itemID, itemAction == "copied", m == "POST" {
            await dataSource.copiedToMac(id: id)
            refreshRevision()
            return HTTPResponse(status: 204)
        }

        if parts == ["api", "schedule"] {
            if m == "GET" { return .json(ShareAPI.ScheduleResponse(jobs: await dataSource.scheduleJobs())) }
            if m == "POST" {
                guard let body = try? JSONDecoder().decode(ShareAPI.ScheduleAccept.self, from: req.body) else {
                    return .error(400, "Send {\"accepted\": [ids]}")
                }
                await dataSource.acceptSchedule(ids: body.accepted)
                refreshRevision()
                return HTTPResponse(status: 204)
            }
            return .error(405, "Method not allowed")
        }

        return .error(404, "Not found")
    }

    private func fileResponse(id: String, req: HTTPRequest) async -> HTTPResponse {
        guard let item = await dataSource.item(id: id) else { return .error(404, "No such item") }
        let url = dataSource.fileURL(for: item)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 else {
            return .error(404, "The file is no longer on the Apple TV")
        }
        var headers: [(String, String)] = [("Content-Type", Self.mimeType(item.fileExtension)), ("Accept-Ranges", "bytes"),
                                           ("ETag", "\"\(item.id)-\(size)\"")]
        if req.query["download"] != nil {
            let name = item.suggestedFileName
            let ascii = name.unicodeScalars.map { $0.isASCII && $0 != "\"" ? String($0) : "_" }.joined()
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ascii
            headers.append(("Content-Disposition", "attachment; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"))
        }
        switch ByteRange.parse(req.header("range"), fileSize: size) {
        case .some(.some(let range)):
            headers.append(("Content-Range", "bytes \(range.start)-\(range.end)/\(size)"))
            return HTTPResponse(status: 206, headers: headers, body: .file(url, range, size: size))
        case .some(.none):
            return HTTPResponse(status: 200, headers: headers, body: .file(url, nil, size: size))
        case .none:
            return HTTPResponse(status: 416, headers: [("Content-Range", "bytes */\(size)")])
        }
    }

    static func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "ts": "video/mp2t"
        case "mp4", "m4v": "video/mp4"
        case "mkv": "video/x-matroska"
        case "mov": "video/quicktime"
        case "avi": "video/x-msvideo"
        default: "application/octet-stream"
        }
    }
}

/// The addresses to show on the TV: `http://living-room.local:8765` and the IP address as a backup.
public enum LocalAddresses {
    public static func ipv4() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let s = host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                if LocalNetworkPolicy.isLocal(s) && !s.hasPrefix("127.") && !s.hasPrefix("169.254.") { result.append(s) }
            }
        }
        return result
    }

    public static var hostName: String {
        var name = ProcessInfo.processInfo.hostName
        if !name.hasSuffix(".local") && !name.contains(".") { name += ".local" }
        return name
    }
}
