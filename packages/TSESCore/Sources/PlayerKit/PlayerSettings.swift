import Foundation

public enum HardwareDecoding: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto, on, off
    public var id: String { rawValue }
    public var label: String { switch self { case .auto: "Auto"; case .on: "On"; case .off: "Off" } }
}

public enum HardwareMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// `hwdec=videotoolbox`: frames stay on the GPU. Fastest.
    case direct
    /// `hwdec=videotoolbox-copy`: frames are copied back. Fixes green frames and artefacts on odd streams.
    case copyBack
    public var id: String { rawValue }
    public var label: String { switch self { case .direct: "Direct (fastest)"; case .copyBack: "Copy-back (most compatible)" } }
}

public enum EnginePreference: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto, apple, ffmpeg
    public var id: String { rawValue }
    public var label: String { switch self { case .auto: "Auto"; case .apple: "Apple (AVPlayer)"; case .ffmpeg: "TSE-S IPTV (FFmpeg)" } }
}

public enum Deinterlacing: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto, on, off
    public var id: String { rawValue }
    public var label: String { switch self { case .auto: "Auto"; case .on: "On"; case .off: "Off" } }
}

public enum AudioOutput: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto, pcmStereo, passthrough
    public var id: String { rawValue }
    public var label: String {
        switch self { case .auto: "Auto"; case .pcmStereo: "PCM stereo"; case .passthrough: "Passthrough (Dolby Digital / Atmos)" }
    }
}

/// Settings › Playback. Defaults match the plan's table.
public struct PlayerSettings: Codable, Sendable, Equatable {
    public var hardwareDecoding: HardwareDecoding = .auto
    public var hardwareMode: HardwareMode = .direct
    public var fallBackToSoftware = true
    public var enginePreference: EnginePreference = .auto
    /// Seconds: 1, 3, 5 or 10.
    public var liveBufferSeconds: Int = 3
    public var deinterlacing: Deinterlacing = .auto
    public var matchFrameRateAndRange = true
    public var audioOutput: AudioOutput = .auto
    public var showStatsOverlay = false

    // Subtitles and audio
    public var subtitleScale: Double = 1.0
    public var subtitleColorHex: String = "#FFFFFF"
    public var audioDelaySeconds: Double = 0
    /// Skip interval for click left/right: 10 or 30 seconds.
    public var skipSeconds: Int = 10

    public static let liveBufferChoices = [1, 3, 5, 10]

    public init() {}

    public static func load(from defaults: UserDefaults = .standard) -> PlayerSettings {
        guard let data = defaults.data(forKey: "tse-s-iptv.playerSettings"),
              let s = try? JSONDecoder().decode(PlayerSettings.self, from: data) else { return PlayerSettings() }
        return s
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: "tse-s-iptv.playerSettings") }
    }
}

/// Long-press › Channel options › Decoder. Saved per `stream_id`.
public enum DecoderOverride: String, Codable, Sendable, CaseIterable, Identifiable {
    case `default`, hardware, software
    public var id: String { rawValue }
    public var label: String { switch self { case .default: "Default"; case .hardware: "Hardware"; case .software: "Software" } }
}

public struct ChannelDecoderOverrides: Sendable {
    private let defaults: UserDefaults
    private static let key = "tse-s-iptv.decoderOverrides"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func override(for streamID: Int) -> DecoderOverride { override(forKey: String(streamID)) }
    public func set(_ value: DecoderOverride, for streamID: Int) { set(value, forKey: String(streamID)) }

    /// Any item: a channel by its stream ID (as above), a film or episode by its decoder key ("movie:12").
    public func override(forKey key: String) -> DecoderOverride {
        let map = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        return map[key].flatMap(DecoderOverride.init(rawValue:)) ?? .default
    }

    public func set(_ value: DecoderOverride, forKey key: String) {
        var map = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        map[key] = value == .default ? nil : value.rawValue
        defaults.set(map, forKey: Self.key)
    }
}

// UserDefaults is documented as thread-safe.
extension UserDefaults: @retroactive @unchecked Sendable {}
