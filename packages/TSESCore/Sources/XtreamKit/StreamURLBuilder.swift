import Foundation

/// Builds playback URLs from the same credentials as the API.
public struct StreamURLBuilder: Sendable {
    public enum LiveFormat: String, Sendable { case hls = "m3u8", ts }

    public let credentials: XtreamCredentials

    public init(credentials: XtreamCredentials) { self.credentials = credentials }

    private var base: String {
        var s = credentials.server.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? s
    }

    private var userPass: String { "\(encode(credentials.username))/\(encode(credentials.password))" }

    /// `/live/U/P/{stream_id}.m3u8` (preferred when the account allows HLS) or `.ts`.
    public func live(streamID: Int, format: LiveFormat) -> URL {
        URL(string: "\(base)/live/\(userPass)/\(streamID).\(format.rawValue)")!
    }

    /// Picks HLS when the account allows it, so AVPlayer can play it; otherwise MPEG-TS.
    public func live(streamID: Int, userInfo: UserInfo?) -> URL {
        live(streamID: streamID, format: (userInfo?.canPlayHLS ?? true) ? .hls : .ts)
    }

    /// `/movie/U/P/{stream_id}.{container_extension}`
    public func movie(streamID: Int, containerExtension: String) -> URL {
        URL(string: "\(base)/movie/\(userPass)/\(streamID).\(containerExtension)")!
    }

    /// `/series/U/P/{episode_id}.{container_extension}`
    public func episode(id: Int, containerExtension: String) -> URL {
        URL(string: "\(base)/series/\(userPass)/\(id).\(containerExtension)")!
    }

    /// `/timeshift/U/P/{duration_minutes}/{YYYY-MM-DD:HH-MM}/{stream_id}.ts`
    /// The start time is formatted in the provider's time zone (from `server_info.timezone`).
    public func catchUp(streamID: Int, start: Date, durationMinutes: Int, serverTimeZone: TimeZone = .current) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = serverTimeZone
        f.dateFormat = "yyyy-MM-dd:HH-mm"
        return URL(string: "\(base)/timeshift/\(userPass)/\(max(1, durationMinutes))/\(f.string(from: start))/\(streamID).ts")!
    }

    public func catchUp(programme: EPGProgramme, streamID: Int, serverTimeZone: TimeZone = .current) -> URL {
        catchUp(streamID: streamID, start: programme.start,
                durationMinutes: Int((programme.duration / 60).rounded(.up)), serverTimeZone: serverTimeZone)
    }

    public var xmltv: URL {
        var c = URLComponents(string: "\(base)/xmltv.php")!
        c.queryItems = [.init(name: "username", value: credentials.username), .init(name: "password", value: credentials.password)]
        return c.url!
    }

    public func m3u(type: String = "m3u_plus", output: String = "ts") -> URL {
        var c = URLComponents(string: "\(base)/get.php")!
        c.queryItems = [
            .init(name: "username", value: credentials.username), .init(name: "password", value: credentials.password),
            .init(name: "type", value: type), .init(name: "output", value: output),
        ]
        return c.url!
    }
}
