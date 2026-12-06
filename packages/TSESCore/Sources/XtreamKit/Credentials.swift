import Foundation

/// The three things a user types to sign in: server URL, username and password.
public struct XtreamCredentials: Sendable, Hashable, Codable {
    /// Scheme, host and port only, e.g. `http://example.com:8080`. No trailing slash, no path.
    public var server: URL
    public var username: String
    public var password: String

    public init(server: URL, username: String, password: String) {
        self.server = Self.normalise(server)
        self.username = username
        self.password = password
    }

    /// Accepts what users actually type: `example.com:8080`, `http://example.com:8080/`,
    /// or a full `player_api.php` URL.
    public init?(serverString: String, username: String, password: String) {
        var text = serverString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !username.isEmpty else { return nil }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") {
            text = "http://" + text
        }
        guard let url = URL(string: text), url.host != nil else { return nil }
        self.init(server: url, username: username, password: password)
    }

    /// Pulls the host and credentials out of an M3U link such as
    /// `http://host:port/get.php?username=U&password=P&type=m3u_plus&output=ts`.
    /// Also accepts `player_api.php` and `xmltv.php` links that carry the same query items.
    public init?(m3uLink: String) {
        let text = m3uLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: text), comps.host != nil,
              let items = comps.queryItems,
              let user = items.first(where: { $0.name.lowercased() == "username" })?.value, !user.isEmpty,
              let pass = items.first(where: { $0.name.lowercased() == "password" })?.value
        else { return nil }
        var base = URLComponents()
        base.scheme = comps.scheme ?? "http"
        base.host = comps.host
        base.port = comps.port
        guard let url = base.url else { return nil }
        self.init(server: url, username: user, password: pass)
    }

    static func normalise(_ url: URL) -> URL {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false) ?? URLComponents()
        c.path = ""
        c.query = nil
        c.fragment = nil
        if c.scheme == nil { c.scheme = "http" }
        return c.url ?? url
    }

    public var isHTTPS: Bool { server.scheme?.lowercased() == "https" }
}

/// A saved sign-in. The password is not stored here: it lives in the Keychain (see `CredentialVault`).
public struct Profile: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var name: String
    public var server: URL
    public var username: String
    public var userAgent: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, server: URL, username: String, userAgent: String? = nil) {
        self.id = id; self.name = name; self.server = server; self.username = username
        self.userAgent = userAgent; self.createdAt = Date()
    }

    public func credentials(password: String) -> XtreamCredentials {
        XtreamCredentials(server: server, username: username, password: password)
    }
}
