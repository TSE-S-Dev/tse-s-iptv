import Foundation

/// Build-time configuration. Values come from the .xcconfig files via Info.plist.
enum AppConfig {
    static let appGroup = "group.cloud.thesoftwareengineer.tse-s-iptv"
    static let urlScheme = "tse-s-iptv"

    /// Shared with the Top Shelf extension when the App Group is available; falls back to standard defaults.
    static let defaults: UserDefaults = UserDefaults(suiteName: appGroup) ?? .standard

    /// Debug builds point at the local Docker test server (TSES_DEFAULT_SERVER in Debug.xcconfig).
    static var defaultServer: String? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "TSESDefaultServer") as? String, !s.isEmpty, !s.hasPrefix("$(") else { return nil }
        return s
    }

    /// Recording and downloads can be compiled out of the App Store build if App Review requires it.
    static var recordingEnabled: Bool {
        #if RECORDING_ENABLED
        return true
        #else
        return false
        #endif
    }

    /// Where the app's complete source is public (the LGPL and MPL require it). Shown in Settings › About › Licences.
    static let sourceCodeURL = "https://github.com/TSE-S-Dev/tse-s-iptv"

    static var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(v) (\(b))"
    }
}

/// Settings › Interface
struct InterfaceSettings: Codable, Equatable {
    enum SortOrder: String, Codable, CaseIterable, Identifiable {
        case provider, name, number
        var id: String { rawValue }
        var label: String { switch self { case .provider: "Provider order"; case .name: "Name"; case .number: "Channel number" } }
    }
    var showChannelNumbers = true
    var use24HourClock = true
    var sortOrder: SortOrder = .provider
    /// Hours added to guide times when a provider's EPG is in the wrong time zone.
    var epgOffsetHours = 0
    /// How far one press or swipe moves through the Live TV channel list.
    var scrollSpeed: ScrollSpeed = .normal
    /// What swipes on the remote's touch surface do while watching live TV.
    var liveSwipes: LiveSwipes = .panels

    /// The first Siri Remote (black, all touch surface) can't click up or down, so swipes can change channel instead.
    enum LiveSwipes: String, Codable, CaseIterable, Identifiable {
        case panels, channels
        var id: String { rawValue }
        var label: String { switch self { case .panels: "Open channel list and options"; case .channels: "Change channel" } }
    }

    enum ScrollSpeed: String, Codable, CaseIterable, Identifiable {
        case normal, fast, fastest
        var id: String { rawValue }
        var rows: Int { switch self { case .normal: 1; case .fast: 3; case .fastest: 5 } }
        var label: String { switch self { case .normal: "Normal (1 row)"; case .fast: "Fast (3 rows)"; case .fastest: "Fastest (5 rows)" } }
    }

    init() {}

    /// Every key is optional, so settings saved before a new one was added still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InterfaceSettings()
        showChannelNumbers = try c.decodeIfPresent(Bool.self, forKey: .showChannelNumbers) ?? d.showChannelNumbers
        use24HourClock = try c.decodeIfPresent(Bool.self, forKey: .use24HourClock) ?? d.use24HourClock
        sortOrder = (try? c.decodeIfPresent(SortOrder.self, forKey: .sortOrder)) ?? d.sortOrder
        epgOffsetHours = try c.decodeIfPresent(Int.self, forKey: .epgOffsetHours) ?? d.epgOffsetHours
        scrollSpeed = (try? c.decodeIfPresent(ScrollSpeed.self, forKey: .scrollSpeed)) ?? d.scrollSpeed
        liveSwipes = (try? c.decodeIfPresent(LiveSwipes.self, forKey: .liveSwipes)) ?? d.liveSwipes
    }
}

/// Settings › Network
struct NetworkSettings: Codable, Equatable {
    var userAgent = "TSE-S-IPTV/1.0"
    var timeoutSeconds = 20
    var refreshIntervalHours = 12
}

/// Settings › Share to Mac
struct ShareSettings: Codable, Equatable {
    enum AutoOff: String, Codable, CaseIterable, Identifiable {
        case thirtyMinutes, twoHours, never
        var id: String { rawValue }
        var label: String { switch self { case .thirtyMinutes: "After 30 minutes"; case .twoHours: "After 2 hours"; case .never: "Always on" } }
        var interval: TimeInterval? { switch self { case .thirtyMinutes: 1800; case .twoHours: 7200; case .never: nil } }
    }
    var port: UInt16 = 8765
    var autoOff: AutoOff = .thirtyMinutes
    var useHTTPS = true
}

extension UserDefaults {
    func decoded<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    func encode<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) { set(data, forKey: key) }
    }
}
