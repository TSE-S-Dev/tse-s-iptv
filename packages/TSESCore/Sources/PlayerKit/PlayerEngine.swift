import Foundation
#if canImport(UIKit)
import UIKit
public typealias PlatformView = UIView
#elseif canImport(AppKit)
import AppKit
public typealias PlatformView = NSView
#endif

public struct PlayerItem: Sendable, Equatable {
    public var url: URL
    public var title: String
    public var subtitle: String?
    public var artworkURL: URL?
    public var isLive: Bool
    public var headers: [String: String]
    /// Lower-case video codec if known; `nil` lets the engine decide.
    public var videoCodec: String?
    /// Key for per-channel decoder overrides and session fallbacks, e.g. `live:123`.
    public var decoderKey: String?

    public init(url: URL, title: String, subtitle: String? = nil, artworkURL: URL? = nil, isLive: Bool,
                headers: [String: String] = [:], videoCodec: String? = nil, decoderKey: String? = nil) {
        self.url = url; self.title = title; self.subtitle = subtitle; self.artworkURL = artworkURL
        self.isLive = isLive; self.headers = headers; self.videoCodec = videoCodec; self.decoderKey = decoderKey
    }

    public var container: String { url.pathExtension.lowercased() }
}

public enum PlaybackState: Sendable, Equatable {
    case idle, loading, playing, paused, buffering, ended
    case failed(String)
}

public struct MediaTrack: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable { case audio, subtitle }
    public var id: String
    public var kind: Kind
    public var title: String
    public var language: String?
    public var isSelected: Bool
    public init(id: String, kind: Kind, title: String, language: String?, isSelected: Bool) {
        self.id = id; self.kind = kind; self.title = title; self.language = language; self.isSelected = isSelected
    }
}

/// Shown by the stats overlay: codec, resolution, decoder in use, dropped frames, bitrate.
public struct PlaybackStats: Sendable, Equatable {
    public var engine: EngineKind
    public var decoder: String
    public var videoCodec: String?
    public var resolution: String?
    public var frameRate: Double?
    public var droppedFrames: Int
    public var totalFrames: Int
    public var bitrate: Double?
    /// Extra lines from the engine: the picture's details, and the player's last error.
    public var extra: [String] = []
    public init(engine: EngineKind, decoder: String, videoCodec: String? = nil, resolution: String? = nil,
                frameRate: Double? = nil, droppedFrames: Int = 0, totalFrames: Int = 0, bitrate: Double? = nil) {
        self.engine = engine; self.decoder = decoder; self.videoCodec = videoCodec; self.resolution = resolution
        self.frameRate = frameRate; self.droppedFrames = droppedFrames; self.totalFrames = totalFrames; self.bitrate = bitrate
    }

    public var lines: [String] {
        var l = ["Engine: \(engine == .avPlayer ? "Apple (AVPlayer)" : "FFmpeg (mpv)")", "Decoder: \(decoder)"]
        if let videoCodec { l.append("Codec: \(videoCodec)") }
        if let resolution { l.append("Resolution: \(resolution)\(frameRate.map { String(format: " @ %.2f fps", $0) } ?? "")") }
        l.append("Dropped frames: \(droppedFrames)\(totalFrames > 0 ? " / \(totalFrames)" : "")")
        if let bitrate { l.append(String(format: "Bitrate: %.2f Mb/s", bitrate / 1_000_000)) }
        return l + extra
    }
}

public enum PlayerEvent: Sendable {
    case state(PlaybackState)
    case time(position: Double, duration: Double?)
    /// A decoder-related problem; the controller may restart in software.
    case decoderTrouble(String)
    case tracksChanged
    /// The sound plays but the picture can't be decoded (e.g. 10-bit H.264 on Apple's player). The message says why.
    case videoUndecodable(String)
}

/// Two backends implement this: `AVPlayerEngine` (AVFoundation) and `FFEngine` (MPVKit).
@MainActor
public protocol PlayerEngine: AnyObject {
    var kind: EngineKind { get }
    var view: PlatformView { get }
    var state: PlaybackState { get }
    var position: Double { get }
    var duration: Double? { get }
    var onEvent: ((PlayerEvent) -> Void)? { get set }

    func load(_ item: PlayerItem, choice: EngineChoice, settings: PlayerSettings, startAt: Double?)
    func play()
    func pause()
    func stop()
    func seek(to seconds: Double)
    func seek(by delta: Double)

    func tracks(_ kind: MediaTrack.Kind) -> [MediaTrack]
    /// `nil` turns subtitles off.
    func select(_ track: MediaTrack?, kind: MediaTrack.Kind)
    func setAudioDelay(_ seconds: Double)
    func stats() -> PlaybackStats
    /// Pre-opens the next and previous channels so zapping takes under a second.
    /// Each pre-opened stream may use a provider connection, so callers only do this with spare connections.
    func preload(_ items: [PlayerItem])
    /// Zooms the picture to fill the view, cropping the edges, instead of fitting it with black bars.
    func setVideoFill(_ fill: Bool)
}

public extension PlayerEngine {
    func preload(_ items: [PlayerItem]) {}
    func setVideoFill(_ fill: Bool) {}

    func seek(by delta: Double) {
        var target = position + delta
        if let d = duration, d > 0 { target = min(target, d - 1) }
        seek(to: max(0, target))
    }
}

@MainActor
public enum PlayerEngineFactory {
    /// Set by `FFmpegEngine.register()` when the FFmpeg engine module is linked.
    public static var ffmpegFactory: (@MainActor () -> PlayerEngine)?

    public static func make(_ kind: EngineKind) -> PlayerEngine {
        switch kind {
        case .avPlayer: AVPlayerEngine()
        case .ffmpeg: ffmpegFactory?() ?? AVPlayerEngine()
        }
    }
}
