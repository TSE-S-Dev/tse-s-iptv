import Foundation

// MARK: - Account

public struct UserInfo: Sendable, Hashable, Codable {
    public var username: String
    public var status: String
    public var isAuthenticated: Bool
    public var expiryDate: Date?
    public var isTrial: Bool
    public var activeConnections: Int
    public var maxConnections: Int
    public var allowedOutputFormats: [String]
    public var message: String?

    public var isActive: Bool { isAuthenticated && status.lowercased() == "active" }
    public var canPlayHLS: Bool { allowedOutputFormats.isEmpty || allowedOutputFormats.contains("m3u8") }

    enum CodingKeys: String, CodingKey {
        case username, status, auth, exp_date, is_trial, active_cons, max_connections, allowed_output_formats, message
    }

    public init(username: String, status: String = "Active", isAuthenticated: Bool = true, expiryDate: Date? = nil,
                isTrial: Bool = false, activeConnections: Int = 0, maxConnections: Int = 1,
                allowedOutputFormats: [String] = ["m3u8", "ts"], message: String? = nil) {
        self.username = username; self.status = status; self.isAuthenticated = isAuthenticated
        self.expiryDate = expiryDate; self.isTrial = isTrial; self.activeConnections = activeConnections
        self.maxConnections = maxConnections; self.allowedOutputFormats = allowedOutputFormats; self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        username = c.flexString(.username) ?? ""
        status = c.flexString(.status) ?? "Unknown"
        isAuthenticated = c.flexBool(.auth)
        expiryDate = c.flexDate(.exp_date)
        isTrial = c.flexBool(.is_trial)
        activeConnections = c.flexInt(.active_cons) ?? 0
        maxConnections = c.flexInt(.max_connections) ?? 1
        allowedOutputFormats = c.flexStringArray(.allowed_output_formats)
        message = c.flexString(.message)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(username, forKey: .username)
        try c.encode(status, forKey: .status)
        try c.encode(isAuthenticated ? 1 : 0, forKey: .auth)
        try c.encodeIfPresent(expiryDate.map { String(Int($0.timeIntervalSince1970)) }, forKey: .exp_date)
        try c.encode(isTrial ? "1" : "0", forKey: .is_trial)
        try c.encode(String(activeConnections), forKey: .active_cons)
        try c.encode(String(maxConnections), forKey: .max_connections)
        try c.encode(allowedOutputFormats, forKey: .allowed_output_formats)
        try c.encodeIfPresent(message, forKey: .message)
    }
}

public struct ServerInfo: Sendable, Hashable, Codable {
    public var url: String?
    public var port: Int?
    public var httpsPort: Int?
    public var serverProtocol: String?
    public var timezone: String?
    public var timestampNow: Date?

    enum CodingKeys: String, CodingKey { case url, port, https_port, server_protocol, timezone, timestamp_now }

    public init(url: String? = nil, port: Int? = nil, httpsPort: Int? = nil, serverProtocol: String? = nil, timezone: String? = nil) {
        self.url = url; self.port = port; self.httpsPort = httpsPort; self.serverProtocol = serverProtocol; self.timezone = timezone
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = c.flexString(.url)
        port = c.flexInt(.port)
        httpsPort = c.flexInt(.https_port)
        serverProtocol = c.flexString(.server_protocol)
        timezone = c.flexString(.timezone)
        timestampNow = c.flexDate(.timestamp_now)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(port.map(String.init), forKey: .port)
        try c.encodeIfPresent(httpsPort.map(String.init), forKey: .https_port)
        try c.encodeIfPresent(serverProtocol, forKey: .server_protocol)
        try c.encodeIfPresent(timezone, forKey: .timezone)
    }
}

public struct LoginResponse: Sendable, Hashable, Decodable {
    public var userInfo: UserInfo
    public var serverInfo: ServerInfo?
    enum CodingKeys: String, CodingKey { case user_info, server_info }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userInfo = try c.decode(UserInfo.self, forKey: .user_info)
        serverInfo = try? c.decodeIfPresent(ServerInfo.self, forKey: .server_info)
    }
}

// MARK: - Catalogue

public enum ContentKind: String, Sendable, Codable, CaseIterable {
    case live, movie, series
}

public struct XtreamCategory: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var parentID: Int?

    enum CodingKeys: String, CodingKey { case category_id, category_name, parent_id }

    public init(id: String, name: String, parentID: Int? = nil) { self.id = id; self.name = name; self.parentID = parentID }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexString(.category_id) ?? "0"
        name = c.flexString(.category_name) ?? "Uncategorised"
        parentID = c.flexInt(.parent_id)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .category_id)
        try c.encode(name, forKey: .category_name)
        try c.encodeIfPresent(parentID, forKey: .parent_id)
    }
}

public struct LiveStream: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var number: Int?
    public var name: String
    public var iconURL: URL?
    public var epgChannelID: String?
    public var categoryID: String?
    public var categoryIDs: [String]
    public var hasArchive: Bool
    public var archiveDurationDays: Int
    public var added: Date?

    enum CodingKeys: String, CodingKey {
        case stream_id, num, name, stream_icon, epg_channel_id, category_id, category_ids, tv_archive, tv_archive_duration, added
    }

    public init(id: Int, number: Int? = nil, name: String, iconURL: URL? = nil, epgChannelID: String? = nil,
                categoryID: String? = nil, hasArchive: Bool = false, archiveDurationDays: Int = 0) {
        self.id = id; self.number = number; self.name = name; self.iconURL = iconURL; self.epgChannelID = epgChannelID
        self.categoryID = categoryID; self.categoryIDs = categoryID.map { [$0] } ?? []
        self.hasArchive = hasArchive; self.archiveDurationDays = archiveDurationDays
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let sid = c.flexInt(.stream_id) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Missing stream_id"))
        }
        id = sid
        number = c.flexInt(.num)
        name = c.flexString(.name) ?? "Channel \(sid)"
        iconURL = c.flexString(.stream_icon).flatMap(URL.init(string:))
        epgChannelID = c.flexString(.epg_channel_id)
        categoryID = c.flexString(.category_id)
        let ids = c.flexStringArray(.category_ids)
        categoryIDs = ids.isEmpty ? (categoryID.map { [$0] } ?? []) : ids
        hasArchive = c.flexBool(.tv_archive)
        archiveDurationDays = c.flexInt(.tv_archive_duration) ?? 0
        added = c.flexDate(.added)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .stream_id)
        try c.encodeIfPresent(number, forKey: .num)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(iconURL?.absoluteString, forKey: .stream_icon)
        try c.encodeIfPresent(epgChannelID, forKey: .epg_channel_id)
        try c.encodeIfPresent(categoryID, forKey: .category_id)
        try c.encode(hasArchive ? 1 : 0, forKey: .tv_archive)
        try c.encode(archiveDurationDays, forKey: .tv_archive_duration)
    }
}

public struct VODStream: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var name: String
    public var posterURL: URL?
    public var rating: Double?
    public var categoryID: String?
    public var containerExtension: String
    public var added: Date?

    enum CodingKeys: String, CodingKey { case stream_id, name, stream_icon, rating, category_id, container_extension, added }

    public init(id: Int, name: String, posterURL: URL? = nil, rating: Double? = nil, categoryID: String? = nil, containerExtension: String = "mp4") {
        self.id = id; self.name = name; self.posterURL = posterURL; self.rating = rating; self.categoryID = categoryID; self.containerExtension = containerExtension
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let sid = c.flexInt(.stream_id) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Missing stream_id"))
        }
        id = sid
        name = c.flexString(.name) ?? "Film \(sid)"
        posterURL = c.flexString(.stream_icon).flatMap(URL.init(string:))
        rating = c.flexDouble(.rating)
        categoryID = c.flexString(.category_id)
        containerExtension = c.flexString(.container_extension) ?? "mp4"
        added = c.flexDate(.added)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .stream_id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(posterURL?.absoluteString, forKey: .stream_icon)
        try c.encodeIfPresent(rating, forKey: .rating)
        try c.encodeIfPresent(categoryID, forKey: .category_id)
        try c.encode(containerExtension, forKey: .container_extension)
    }
}

/// Extra detail shared by `get_vod_info` and `get_series_info`.
public struct MediaDetails: Sendable, Hashable, Codable {
    public var plot: String?
    public var cast: String?
    public var director: String?
    public var genre: String?
    public var releaseDate: String?
    public var rating: Double?
    public var durationSeconds: Int?
    public var posterURL: URL?
    public var backdropURL: URL?
    public var youtubeTrailer: String?

    enum CodingKeys: String, CodingKey {
        case plot, description, cast, actors, director, genre, releasedate, releaseDate, release_date, rating,
             duration_secs, movie_image, cover, cover_big, backdrop_path, youtube_trailer
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plot = c.flexString(.plot) ?? c.flexString(.description)
        cast = c.flexString(.cast) ?? c.flexString(.actors)
        director = c.flexString(.director)
        genre = c.flexString(.genre)
        releaseDate = c.flexString(.releasedate) ?? c.flexString(.releaseDate) ?? c.flexString(.release_date)
        rating = c.flexDouble(.rating)
        durationSeconds = c.flexInt(.duration_secs)
        posterURL = (c.flexString(.movie_image) ?? c.flexString(.cover_big) ?? c.flexString(.cover)).flatMap(URL.init(string:))
        // backdrop_path is usually an array of URLs, sometimes a single string.
        backdropURL = c.flexStringArray(.backdrop_path).first.flatMap(URL.init(string:))
        youtubeTrailer = c.flexString(.youtube_trailer)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(plot, forKey: .plot)
        try c.encodeIfPresent(cast, forKey: .cast)
        try c.encodeIfPresent(director, forKey: .director)
        try c.encodeIfPresent(genre, forKey: .genre)
        try c.encodeIfPresent(releaseDate, forKey: .releasedate)
        try c.encodeIfPresent(rating, forKey: .rating)
        try c.encodeIfPresent(durationSeconds, forKey: .duration_secs)
        try c.encodeIfPresent(posterURL?.absoluteString, forKey: .movie_image)
        try c.encodeIfPresent(backdropURL.map { [$0.absoluteString] }, forKey: .backdrop_path)
        try c.encodeIfPresent(youtubeTrailer, forKey: .youtube_trailer)
    }
}

public struct VODInfo: Sendable, Hashable, Decodable {
    public var details: MediaDetails
    public var stream: VODStream?
    enum CodingKeys: String, CodingKey { case info, movie_data }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // `info` is an empty array on some panels when there are no details.
        details = (try? c.decodeIfPresent(MediaDetails.self, forKey: .info)) ?? MediaDetails()
        stream = try? c.decodeIfPresent(VODStream.self, forKey: .movie_data)
    }
}

public struct SeriesSummary: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var name: String
    public var coverURL: URL?
    public var plot: String?
    public var rating: Double?
    public var categoryID: String?
    public var lastModified: Date?

    enum CodingKeys: String, CodingKey { case series_id, name, cover, plot, rating, category_id, last_modified }

    public init(id: Int, name: String, coverURL: URL? = nil, plot: String? = nil, categoryID: String? = nil) {
        self.id = id; self.name = name; self.coverURL = coverURL; self.plot = plot; self.categoryID = categoryID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let sid = c.flexInt(.series_id) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Missing series_id"))
        }
        id = sid
        name = c.flexString(.name) ?? "Series \(sid)"
        coverURL = c.flexString(.cover).flatMap(URL.init(string:))
        plot = c.flexString(.plot)
        rating = c.flexDouble(.rating)
        categoryID = c.flexString(.category_id)
        lastModified = c.flexDate(.last_modified)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .series_id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(coverURL?.absoluteString, forKey: .cover)
        try c.encodeIfPresent(plot, forKey: .plot)
        try c.encodeIfPresent(rating, forKey: .rating)
        try c.encodeIfPresent(categoryID, forKey: .category_id)
    }
}

public struct Episode: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var episodeNumber: Int
    public var season: Int
    public var title: String
    public var containerExtension: String
    public var plot: String?
    public var durationSeconds: Int?
    public var imageURL: URL?

    enum CodingKeys: String, CodingKey { case id, episode_num, season, title, container_extension, info }
    enum InfoKeys: String, CodingKey { case plot, duration_secs, movie_image }

    public init(id: Int, episodeNumber: Int, season: Int, title: String, containerExtension: String = "mp4") {
        self.id = id; self.episodeNumber = episodeNumber; self.season = season; self.title = title; self.containerExtension = containerExtension
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let eid = c.flexInt(.id) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Missing episode id"))
        }
        id = eid
        episodeNumber = c.flexInt(.episode_num) ?? 0
        season = c.flexInt(.season) ?? 1
        title = c.flexString(.title) ?? "Episode \(episodeNumber)"
        containerExtension = c.flexString(.container_extension) ?? "mp4"
        if let info = try? c.nestedContainer(keyedBy: InfoKeys.self, forKey: .info) {
            plot = info.flexString(.plot)
            durationSeconds = info.flexInt(.duration_secs)
            imageURL = info.flexString(.movie_image).flatMap(URL.init(string:))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(String(id), forKey: .id)
        try c.encode(episodeNumber, forKey: .episode_num)
        try c.encode(season, forKey: .season)
        try c.encode(title, forKey: .title)
        try c.encode(containerExtension, forKey: .container_extension)
        var info = c.nestedContainer(keyedBy: InfoKeys.self, forKey: .info)
        try info.encodeIfPresent(plot, forKey: .plot)
        try info.encodeIfPresent(durationSeconds, forKey: .duration_secs)
        try info.encodeIfPresent(imageURL?.absoluteString, forKey: .movie_image)
    }
}

public struct SeriesInfo: Sendable, Hashable, Decodable {
    public var details: MediaDetails
    public var seasons: [Int]
    /// Episodes grouped by season number, each sorted by episode number.
    public var episodesBySeason: [Int: [Episode]]

    enum CodingKeys: String, CodingKey { case info, seasons, episodes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        details = (try? c.decodeIfPresent(MediaDetails.self, forKey: .info)) ?? MediaDetails()

        var grouped: [Int: [Episode]] = [:]
        // `episodes` is normally {"1": [...], "2": [...]}, but some panels send a flat or nested array.
        if let dict = try? c.decode([String: [Lenient<Episode>]].self, forKey: .episodes) {
            for (key, list) in dict {
                for ep in list.compactMap(\.value) {
                    let season = ep.season > 0 ? ep.season : (Int(key) ?? 1)
                    var e = ep; e.season = season
                    grouped[season, default: []].append(e)
                }
            }
        } else if let nested = try? c.decode([[Lenient<Episode>]].self, forKey: .episodes) {
            for ep in nested.joined().compactMap(\.value) { grouped[ep.season, default: []].append(ep) }
        } else if let flat = try? c.decode([Lenient<Episode>].self, forKey: .episodes) {
            for ep in flat.compactMap(\.value) { grouped[ep.season, default: []].append(ep) }
        }
        episodesBySeason = grouped.mapValues { $0.sorted { $0.episodeNumber < $1.episodeNumber } }

        var seasonNumbers = Set(grouped.keys)
        if let raw = try? c.decode([FlexibleValue].self, forKey: .seasons) {
            for s in raw { if let n = s["season_number"]?.intValue { seasonNumbers.insert(n) } }
        }
        seasons = seasonNumbers.sorted()
    }
}

/// Decodes an element, or yields `nil` instead of failing the whole list.
public struct Lenient<T: Decodable & Sendable>: Decodable, Sendable {
    public let value: T?
    public init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

// MARK: - EPG

public struct EPGProgramme: Sendable, Hashable, Codable, Identifiable {
    public var id: String { "\(channelID)|\(Int(start.timeIntervalSince1970))" }
    public var channelID: String
    public var title: String
    public var description: String?
    public var start: Date
    public var end: Date
    public var hasArchive: Bool

    public init(channelID: String, title: String, description: String? = nil, start: Date, end: Date, hasArchive: Bool = false) {
        self.channelID = channelID; self.title = title; self.description = description
        self.start = start; self.end = end; self.hasArchive = hasArchive
    }

    public var duration: TimeInterval { end.timeIntervalSince(start) }
    public func isLive(at date: Date = Date()) -> Bool { start <= date && date < end }
    public func progress(at date: Date = Date()) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(start) / duration))
    }
}

/// One entry of `get_short_epg` / `get_simple_data_table` (Base64 title and description).
struct ShortEPGEntry: Decodable, Sendable {
    var programme: EPGProgramme?

    enum CodingKeys: String, CodingKey {
        case epg_id, channel_id, title, description, start_timestamp, stop_timestamp, start, end, stop, has_archive, now_playing
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let start = c.flexDate(.start_timestamp) ?? Self.parse(c.flexString(.start))
        let end = c.flexDate(.stop_timestamp) ?? Self.parse(c.flexString(.end) ?? c.flexString(.stop))
        guard let start, let end else { programme = nil; return }
        programme = EPGProgramme(
            channelID: c.flexString(.channel_id) ?? c.flexString(.epg_id) ?? "",
            title: (c.flexString(.title) ?? "").base64DecodedOrSelf,
            description: c.flexString(.description)?.base64DecodedOrSelf,
            start: start, end: end,
            hasArchive: c.flexBool(.has_archive)
        )
    }

    /// Fallback for panels that only send "YYYY-MM-DD HH:MM:SS" in server time (assumed UTC).
    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: s)
    }
}

struct EPGListingsResponse: Decodable {
    var listings: [EPGProgramme]
    enum CodingKeys: String, CodingKey { case epg_listings }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decode([Lenient<ShortEPGEntry>].self, forKey: .epg_listings)) ?? []
        listings = raw.compactMap { $0.value?.programme }.sorted { $0.start < $1.start }
    }
}

