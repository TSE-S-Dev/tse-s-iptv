import Foundation

public enum EngineKind: String, Sendable, Codable {
    case avPlayer
    case ffmpeg
}

/// What mpv's `hwdec` option should be.
public enum HWDec: String, Sendable, Equatable {
    case videotoolbox = "videotoolbox"
    case videotoolboxCopy = "videotoolbox-copy"
    case none = "no"

    public var isHardware: Bool { self != .none }
}

public struct EngineChoice: Sendable, Equatable {
    public var engine: EngineKind
    public var hwdec: HWDec
    /// Set when the user asked for software decoding but the FFmpeg engine isn't built in.
    public var softwareUnavailable = false

    public init(engine: EngineKind, hwdec: HWDec, softwareUnavailable: Bool = false) {
        self.engine = engine
        self.hwdec = hwdec
        self.softwareUnavailable = softwareUnavailable
    }
}

/// The decision table from "Playback engine and hardware decoding".
public enum DecoderPolicy {
    /// Codecs the Apple TV chip decodes in hardware. (Re-check AV1 when an Apple TV with an AV1 decoder ships.)
    public static let hardwareCodecs: Set<String> = ["h264", "avc", "avc1", "hevc", "h265", "hvc1", "hev1"]
    /// Codecs that Auto always sends to software.
    public static let softwareOnlyCodecs: Set<String> = ["mpeg2", "mpeg2video", "mpeg1", "vp8", "vp9", "av1", "vc1", "wmv3", "mpeg4", "xvid"]
    /// Containers AVPlayer handles natively.
    public static let avPlayerContainers: Set<String> = ["m3u8", "mp4", "m4v", "mov", "mp3", "aac", "m4a"]

    /// Is the FFmpeg engine present? Set by `FFmpegEngine.register()` at launch; false in the App Store build,
    /// which plays MKV (H.264/HEVC) natively instead. Written once at launch, before any playback.
    nonisolated(unsafe) public static var ffmpegAvailable = false

    /// - Parameters:
    ///   - container: file extension of the URL (`m3u8`, `ts`, `mkv` …).
    ///   - videoCodec: codec name if known (from a previous probe or the provider), lower-case.
    ///   - session: the side this item switched to automatically this session (see `DecoderSwitcher`);
    ///     it wins over the per-channel override, which is what failed.
    public static func choose(container: String, videoCodec: String?, settings: PlayerSettings,
                              override: DecoderOverride = .default, session: DecoderOverride = .default,
                              ffmpegAvailable: Bool = DecoderPolicy.ffmpegAvailable) -> EngineChoice {
        let container = container.lowercased()
        let codec = videoCodec?.lowercased()

        var decoding = settings.hardwareDecoding
        switch override {
        case .hardware: decoding = .on
        case .software: decoding = .off
        case .default: break
        }
        switch session {
        case .hardware: decoding = .on
        case .software: decoding = .off
        case .default: break
        }

        let hw: HWDec = settings.hardwareMode == .copyBack ? .videotoolboxCopy : .videotoolbox

        // Off: AVPlayer can't decode in software, so every stream goes to the FFmpeg engine.
        if decoding == .off {
            guard ffmpegAvailable else { return EngineChoice(engine: .avPlayer, hwdec: hw, softwareUnavailable: true) }
            return EngineChoice(engine: .ffmpeg, hwdec: .none)
        }

        let codecNeedsSoftware = codec.map { softwareOnlyCodecs.contains($0) } ?? false
        let hwdec: HWDec = (decoding == .auto && codecNeedsSoftware) ? .none : hw

        guard ffmpegAvailable else { return EngineChoice(engine: .avPlayer, hwdec: hw) }

        switch settings.enginePreference {
        case .apple:
            return EngineChoice(engine: .avPlayer, hwdec: hw)
        case .ffmpeg:
            return EngineChoice(engine: .ffmpeg, hwdec: hwdec)
        case .auto:
            if avPlayerContainers.contains(container) && !codecNeedsSoftware {
                return EngineChoice(engine: .avPlayer, hwdec: hw)
            }
            return EngineChoice(engine: .ffmpeg, hwdec: hwdec)
        }
    }

    /// mpv options for a choice and the user's settings.
    public static func mpvOptions(for choice: EngineChoice, settings: PlayerSettings, isLive: Bool,
                                  userAgent: String?, cacheDirectory: String? = nil) -> [(String, String)] {
        var o: [(String, String)] = [
            ("hwdec", choice.hwdec.rawValue),
            ("vo", "gpu-next"),
            ("gpu-api", "vulkan"),
            ("gpu-context", "moltenvk"),
            ("keep-open", "yes"),
            ("cache", "yes"),
            ("cache-secs", String(isLive ? settings.liveBufferSeconds : 30)),
            ("demuxer-readahead-secs", String(isLive ? settings.liveBufferSeconds : 20)),
            ("network-timeout", "15"),
            ("audio-delay", String(format: "%.3f", settings.audioDelaySeconds)),
            ("sub-scale", String(format: "%.2f", settings.subtitleScale)),
            ("sub-color", settings.subtitleColorHex),
        ]
        switch settings.deinterlacing {
        case .auto: o.append(("deinterlace", "auto"))
        case .on: o.append(("deinterlace", "yes")); o.append(("vf", "bwdif"))
        case .off: o.append(("deinterlace", "no"))
        }
        switch settings.audioOutput {
        case .auto: break
        case .pcmStereo: o.append(("audio-channels", "stereo"))
        case .passthrough: o.append(("audio-spdif", "ac3,eac3,truehd"))
        }
        if let userAgent { o.append(("user-agent", userAgent)) }
        if isLive {
            // Pause live TV into a rolling buffer kept on disk (up to ~30 minutes at typical bitrates).
            o.append(("demuxer-seekable-cache", "yes"))
            o.append(("demuxer-max-back-bytes", String(1_500 * 1_024 * 1_024)))
            if let cacheDirectory {
                o.append(("cache-on-disk", "yes"))
                o.append(("demuxer-cache-dir", cacheDirectory))
            }
        }
        return o
    }
}

/// Watches decoder health and says when playback should restart in software.
/// Triggers on a decoder error, or when more than 30% of frames drop over 5 seconds.
public struct FallbackMonitor: Sendable {
    public struct Sample: Sendable {
        public var time: TimeInterval
        public var totalFrames: Int
        public var droppedFrames: Int
        public init(time: TimeInterval, totalFrames: Int, droppedFrames: Int) {
            self.time = time; self.totalFrames = totalFrames; self.droppedFrames = droppedFrames
        }
    }

    public var window: TimeInterval = 5
    public var threshold: Double = 0.30
    private var samples: [Sample] = []

    public init(window: TimeInterval = 5, threshold: Double = 0.30) {
        self.window = window
        self.threshold = threshold
    }

    public mutating func reset() { samples.removeAll() }

    /// Adds cumulative counters; returns true when the drop ratio over the window exceeds the threshold.
    public mutating func add(_ s: Sample) -> Bool {
        samples.append(s)
        samples.removeAll { s.time - $0.time > window + 1 }
        guard let first = samples.first(where: { s.time - $0.time <= window }), s.time - first.time >= window * 0.8 else {
            return false
        }
        let frames = s.totalFrames - first.totalFrames
        let dropped = s.droppedFrames - first.droppedFrames
        guard frames > 0 else { return false }
        return Double(dropped) / Double(frames) > threshold
    }
}

/// Remembers which side each item switched to automatically (`live:123` → software, say), so the next
/// time it opens it starts on the side that worked. Session only: cleared when the app restarts.
@MainActor
public final class SessionFallbacks {
    public static let shared = SessionFallbacks()
    private var sides: [String: DecoderOverride] = [:]
    public init() {}
    public func side(for key: String) -> DecoderOverride { sides[key] ?? .default }
    public func set(_ side: DecoderOverride, for key: String) { sides[key] = side }
}

public enum DecoderSide: Sendable, Equatable {
    case hardware, software
    public var other: DecoderSide { self == .hardware ? .software : .hardware }
    public var asOverride: DecoderOverride { self == .hardware ? .hardware : .software }
}

public extension EngineChoice {
    /// Apple's player always decodes in hardware; the FFmpeg engine is hardware unless `hwdec` is off.
    var side: DecoderSide { hwdec.isHardware ? .hardware : .software }
}

/// Switches between hardware and software decoding, both ways, for one item: on a decoder error, on too
/// many dropped frames, and when nothing has played `startTimeout` seconds after loading. Each side is
/// tried once per item, so it never bounces back and forth; when both have failed the item fails.
public struct DecoderSwitcher: Sendable {
    public var startTimeout: TimeInterval

    private var tried: Set<DecoderSide> = []
    private var loadedAt: TimeInterval = 0
    private var lastPosition: Double?
    private var advances = 0
    public private(set) var started = false

    public init(startTimeout: TimeInterval = 15) { self.startTimeout = startTimeout }

    /// A different item (another channel or film): every side may be tried again.
    public mutating func reset() { tried.removeAll() }

    /// Call on every load, including a switch, with the side being loaded.
    public mutating func loaded(_ side: DecoderSide, at time: TimeInterval) {
        tried.insert(side)
        loadedAt = time
        lastPosition = nil
        advances = 0
        started = false
    }

    /// Feed the position once a second. Playback counts as started after two steady steps forward
    /// (a jump to a resume point doesn't count). Returns true once, when the start timeout passes first.
    public mutating func check(position: Double, at time: TimeInterval) -> Bool {
        guard !started else { return false }
        if let last = lastPosition {
            let step = position - last
            advances = (step > 0.1 && step < 3) ? advances + 1 : 0
        }
        lastPosition = position
        if advances >= 2 { started = true; return false }
        return time - loadedAt >= startTimeout
    }

    /// Restart the timeout, e.g. after the user paused before anything played.
    public mutating func restartClock(at time: TimeInterval) {
        loadedAt = time
        lastPosition = nil
        advances = 0
    }

    /// Both hardware and software have been tried for this item.
    public var triedBoth: Bool { tried.count == 2 }

    /// The side to switch to after `current` failed, or nil when there's nothing left to try.
    public func next(after current: DecoderSide, softwareAvailable: Bool) -> DecoderSide? {
        guard softwareAvailable else { return nil }  // without FFmpeg there's only Apple's player
        let other = current.other
        return tried.contains(other) ? nil : other
    }
}
