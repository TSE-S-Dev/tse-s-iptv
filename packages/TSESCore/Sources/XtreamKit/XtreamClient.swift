import Foundation

public enum XtreamError: Error, LocalizedError, Sendable, Equatable {
    case invalidCredentials
    case accountInactive(status: String)
    case http(status: Int)
    case decoding(String)
    case network(String)
    case connectionLimitReached(active: Int, max: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidCredentials: return "The server rejected the username or password."
        case .accountInactive(let s): return "This account is not active (status: \(s))."
        case .http(let code): return "The server answered with HTTP \(code)."
        case .decoding(let d): return "The server's reply could not be read: \(d)"
        case .network(let d): return "Could not reach the server: \(d)"
        case .connectionLimitReached(let a, let m):
            return "Your account is using \(a) of \(m) connections. Stop something else first."
        }
    }
}

/// Wraps `player_api.php` and the other Xtream endpoints. Every feature talks to the provider through this.
public actor XtreamClient {
    public static let defaultUserAgent = "TSE-S-IPTV/1.0"

    public nonisolated let credentials: XtreamCredentials
    public nonisolated let userAgent: String
    public nonisolated let urls: StreamURLBuilder
    private let session: URLSession
    private let timeout: TimeInterval
    public private(set) var lastLogin: LoginResponse?

    public init(credentials: XtreamCredentials, userAgent: String = XtreamClient.defaultUserAgent,
                timeout: TimeInterval = 20, session: URLSession? = nil) {
        self.credentials = credentials
        self.userAgent = userAgent.isEmpty ? Self.defaultUserAgent : userAgent
        self.urls = StreamURLBuilder(credentials: credentials)
        self.timeout = timeout
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = timeout
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.httpAdditionalHeaders = ["User-Agent": self.userAgent]
            self.session = URLSession(configuration: cfg)
        }
    }

    // MARK: Request building

    public nonisolated func apiURL(action: String? = nil, _ extra: [String: String] = [:]) -> URL {
        var c = URLComponents(url: credentials.server.appendingPathComponent("player_api.php"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "username", value: credentials.username),
                     URLQueryItem(name: "password", value: credentials.password)]
        if let action { items.append(.init(name: "action", value: action)) }
        for key in extra.keys.sorted() { items.append(.init(name: key, value: extra[key])) }
        c.queryItems = items
        return c.url!
    }

    /// Headers for players and recorders that open stream URLs themselves.
    public nonisolated var streamHeaders: [String: String] { ["User-Agent": userAgent] }

    func data(from url: URL) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw XtreamError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 { throw XtreamError.invalidCredentials }
            guard (200..<300).contains(http.statusCode) else { throw XtreamError.http(status: http.statusCode) }
        }
        return data
    }

    func get<T: Decodable>(_ type: T.Type, action: String?, _ extra: [String: String] = [:]) async throws -> T {
        let data = try await data(from: apiURL(action: action, extra))
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw XtreamError.decoding(String(describing: error))
        }
    }

    /// Decodes a list leniently: bad entries are skipped; a non-list reply (some panels send `{}` or `""`) is empty.
    func list<T: Decodable & Sendable>(_ type: T.Type, action: String, _ extra: [String: String] = [:]) async throws -> [T] {
        let data = try await data(from: apiURL(action: action, extra))
        if let items = try? JSONDecoder().decode([Lenient<T>].self, from: data) {
            return items.compactMap(\.value)
        }
        return []
    }

    // MARK: Account

    /// Signs in. Throws `invalidCredentials` or `accountInactive` when the provider refuses.
    @discardableResult
    public func login() async throws -> LoginResponse {
        let data = try await data(from: apiURL())
        guard let response = try? JSONDecoder().decode(LoginResponse.self, from: data) else {
            // Many panels answer bad credentials with `{"user_info":{"auth":0}}` or an empty body.
            throw XtreamError.invalidCredentials
        }
        guard response.userInfo.isAuthenticated else { throw XtreamError.invalidCredentials }
        guard response.userInfo.isActive else { throw XtreamError.accountInactive(status: response.userInfo.status) }
        lastLogin = response
        return response
    }

    /// Fresh account status, used before recordings and downloads to respect `max_connections`.
    public func accountStatus() async throws -> UserInfo {
        try await login().userInfo
    }

    /// Throws `connectionLimitReached` if opening `additional` more connections would go over the limit.
    public func ensureConnectionsAvailable(additional: Int = 1) async throws {
        let info = try await accountStatus()
        if info.maxConnections > 0 && info.activeConnections + additional > info.maxConnections {
            throw XtreamError.connectionLimitReached(active: info.activeConnections, max: info.maxConnections)
        }
    }

    public var serverTimeZone: TimeZone {
        lastLogin?.serverInfo?.timezone.flatMap(TimeZone.init(identifier:)) ?? .current
    }

    // MARK: Catalogue

    public func categories(_ kind: ContentKind) async throws -> [XtreamCategory] {
        switch kind {
        case .live: return try await list(XtreamCategory.self, action: "get_live_categories")
        case .movie: return try await list(XtreamCategory.self, action: "get_vod_categories")
        case .series: return try await list(XtreamCategory.self, action: "get_series_categories")
        }
    }

    public func liveStreams(categoryID: String? = nil) async throws -> [LiveStream] {
        try await list(LiveStream.self, action: "get_live_streams", categoryID.map { ["category_id": $0] } ?? [:])
    }

    public func vodStreams(categoryID: String? = nil) async throws -> [VODStream] {
        try await list(VODStream.self, action: "get_vod_streams", categoryID.map { ["category_id": $0] } ?? [:])
    }

    public func vodInfo(id: Int) async throws -> VODInfo {
        try await get(VODInfo.self, action: "get_vod_info", ["vod_id": String(id)])
    }

    public func series(categoryID: String? = nil) async throws -> [SeriesSummary] {
        try await list(SeriesSummary.self, action: "get_series", categoryID.map { ["category_id": $0] } ?? [:])
    }

    public func seriesInfo(id: Int) async throws -> SeriesInfo {
        try await get(SeriesInfo.self, action: "get_series_info", ["series_id": String(id)])
    }

    // MARK: EPG

    /// Now/next for one channel. Titles and descriptions arrive Base64-encoded and are decoded here.
    public func shortEPG(streamID: Int, limit: Int = 4) async throws -> [EPGProgramme] {
        let data = try await data(from: apiURL(action: "get_short_epg", ["stream_id": String(streamID), "limit": String(limit)]))
        return (try? JSONDecoder().decode(EPGListingsResponse.self, from: data).listings) ?? []
    }

    /// The channel's guide including which programmes have a catch-up archive.
    public func catchUpEPG(streamID: Int) async throws -> [EPGProgramme] {
        let data = try await data(from: apiURL(action: "get_simple_data_table", ["stream_id": String(streamID)]))
        return (try? JSONDecoder().decode(EPGListingsResponse.self, from: data).listings) ?? []
    }

    /// Downloads and parses the full XMLTV guide with a streaming parser.
    public func fullGuide(channelIDs: Set<String>? = nil, window: DateInterval? = nil) async throws -> [EPGProgramme] {
        let data = try await data(from: urls.xmltv)
        return XMLTVParser.parse(data: data, channelIDs: channelIDs, window: window)
    }
}
