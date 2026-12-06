// FFmpeg engine (MPVKit: libmpv + FFmpeg, LGPL build), rendering with mpv's gpu-next through
// Vulkan on MoltenVK into a CAMetalLayer. Compiled on tvOS and iOS, where PlayerKit links MPVKit.

#if canImport(Libmpv) && canImport(UIKit)
import Foundation
import Libmpv
import PlayerKit
import MediaRemux
import RecordKit
import QuartzCore
import UIKit

/// Link this module and call `register()` at launch to add the FFmpeg engine. Builds without it
/// (the App Store build) still play MKV with H.264/HEVC natively through `MKVRemux`.
public enum FFmpegEngine {
    @MainActor public static func register() {
        DecoderPolicy.ffmpegAvailable = true
        PlayerEngineFactory.ffmpegFactory = { FFEngine() }
        RecordingManager.defaultRemuxer = FFRemuxer()
    }
}

/// MoltenVK sometimes sets the drawable size to 1x1 to force a presentation to complete, which causes
/// flicker or leaves the picture stuck at 1x1. Ignore those sizes (https://github.com/mpv-player/mpv/pull/13651).
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue } }
    }
}

final class MetalLayerView: UIView {
    override class var layerClass: AnyClass { MPVMetalLayer.self }
    var metalLayer: MPVMetalLayer { layer as! MPVMetalLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.contentsScale = UIScreen.main.nativeScale
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// What mpv's wake-up callback points at. It holds the engine weakly, so a callback that arrives while
/// the engine is going away does nothing.
private final class MPVWakeupTarget: @unchecked Sendable {
    weak var engine: FFEngine?
}

/// mpv calls this on its own threads (often the video thread), so it must not be main-actor isolated:
/// it only hops to the main thread, where events are read.
private func mpvWakeup(_ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let target = Unmanaged<MPVWakeupTarget>.fromOpaque(ctx).takeUnretainedValue()
    DispatchQueue.main.async {
        MainActor.assumeIsolated { target.engine?.drainEvents() }
    }
}

@MainActor
public final class FFEngine: PlayerEngine {
    public let kind: EngineKind = .ffmpeg
    private let metalView = MetalLayerView()
    public var view: PlatformView { metalView }
    public private(set) var state: PlaybackState = .idle { didSet { if state != oldValue { onEvent?(.state(state)) } } }
    public var onEvent: ((PlayerEvent) -> Void)?

    // nonisolated(unsafe) so deinit can shut mpv down; otherwise only touched on the main actor.
    nonisolated(unsafe) private var mpv: OpaquePointer?
    nonisolated(unsafe) private var timer: Timer?
    private let wakeupTarget = MPVWakeupTarget()
    private var eventQueue = DispatchQueue(label: "cloud.thesoftwareengineer.tse-s-iptv.mpv-events")
    private var choice = EngineChoice(engine: .ffmpeg, hwdec: .videotoolbox)

    private var observers: [NSObjectProtocol] = []

    public init() {
        wakeupTarget.engine = self
        // Without this the picture stays black after returning from the Home screen.
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setString("vid", "no") }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setString("vid", "auto") }
        })
    }

    public var position: Double { getDouble("time-pos") ?? 0 }
    public var duration: Double? { getDouble("duration").flatMap { $0 > 0 ? $0 : nil } }

    public func load(_ item: PlayerItem, choice: EngineChoice, settings: PlayerSettings, startAt: Double?) {
        destroy()
        self.choice = choice
        state = .loading
        guard let handle = mpv_create() else { state = .failed("Could not start the FFmpeg engine"); return }
        mpv = handle

        // mpv takes the CAMetalLayer's address as its window ID.
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(metalView.metalLayer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &wid)
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveBuffer").path
        try? FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
        for (k, v) in DecoderPolicy.mpvOptions(for: choice, settings: settings, isLive: item.isLive,
                                               userAgent: item.headers["User-Agent"], cacheDirectory: cacheDir) {
            mpv_set_option_string(handle, k, v)
        }
        if let startAt, startAt > 0 { mpv_set_option_string(handle, "start", String(startAt)) }
        mpv_set_option_string(handle, "panscan", videoFill ? "1.0" : "0.0")
        guard mpv_initialize(handle) >= 0 else { state = .failed("Could not initialise mpv"); return }

        mpv_request_log_messages(handle, "warn")
        // The target outlives mpv: it is released only after deinit has destroyed the mpv handle.
        mpv_set_wakeup_callback(handle, mpvWakeup, Unmanaged.passUnretained(wakeupTarget).toOpaque())

        command(["loadfile", item.url.absoluteString])
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onEvent?(.time(position: self.position, duration: self.duration))
            }
        }
    }

    public func play() { setFlag("pause", false); state = .playing }
    public func pause() { setFlag("pause", true); state = .paused }
    public func stop() {
        destroy()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        state = .idle
    }
    public func seek(to seconds: Double) { command(["seek", String(seconds), "absolute"]) }

    public func tracks(_ kind: MediaTrack.Kind) -> [MediaTrack] {
        guard let count = getInt("track-list/count") else { return [] }
        let wanted = kind == .audio ? "audio" : "sub"
        return (0..<count).compactMap { i in
            guard getString("track-list/\(i)/type") == wanted, let id = getInt("track-list/\(i)/id") else { return nil }
            let lang = getString("track-list/\(i)/lang")
            // "Italian (AAC)" rather than "ita", as Apple's player shows them; the file's own title when it has one.
            let language = lang.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? lang
            var title = getString("track-list/\(i)/title") ?? language ?? "Track \(id)"
            if kind == .audio, let codec = getString("track-list/\(i)/codec"), !codec.isEmpty {
                title += " (\(Self.codecName(codec)))"
            }
            return MediaTrack(id: String(id), kind: kind, title: title, language: lang,
                              isSelected: getFlag("track-list/\(i)/selected") ?? false)
        }
    }

    private static func codecName(_ codec: String) -> String {
        switch codec.lowercased() {
        case "aac": "AAC"
        case "ac3": "Dolby Digital"
        case "eac3": "Dolby Digital Plus"
        case "truehd": "Dolby TrueHD"
        case "dts": "DTS"
        case "mp3": "MP3"
        case "mp2": "MP2"
        case "opus": "Opus"
        case "flac": "FLAC"
        case "vorbis": "Vorbis"
        default: codec.uppercased()
        }
    }

    public func select(_ track: MediaTrack?, kind: MediaTrack.Kind) {
        setString(kind == .audio ? "aid" : "sid", track?.id ?? "no")
        onEvent?(.tracksChanged)
    }

    public func setAudioDelay(_ seconds: Double) { setString("audio-delay", String(seconds)) }

    /// Zoom to fill: mpv's pan-and-scan crops the picture's edges until it fills the view (1), or fits it (0).
    /// Kept so it carries over when mpv restarts (a new item, or a switch of decoder).
    public func setVideoFill(_ fill: Bool) {
        videoFill = fill
        setString("panscan", fill ? "1.0" : "0.0")
    }
    private var videoFill = false

    public func stats() -> PlaybackStats {
        let hw = getString("hwdec-current") ?? "no"
        let w = getInt("video-params/w"), h = getInt("video-params/h")
        return PlaybackStats(
            engine: .ffmpeg,
            decoder: hw == "no" || hw.isEmpty ? "FFmpeg (software)" : "VideoToolbox (\(hw))",
            videoCodec: getString("video-codec"),
            resolution: (w != nil && h != nil) ? "\(w!)×\(h!)" : nil,
            frameRate: getDouble("container-fps"),
            droppedFrames: (getInt("frame-drop-count") ?? 0) + (getInt("decoder-frame-drop-count") ?? 0),
            totalFrames: getInt("estimated-frame-number") ?? 0,
            bitrate: getDouble("video-bitrate"))
    }

    // MARK: mpv plumbing

    deinit {
        timer?.invalidate()
        if let mpv { mpv_terminate_destroy(mpv) }
    }

    fileprivate func drainEvents() {
        guard let mpv else { return }
        while true {
            guard let event = mpv_wait_event(mpv, 0)?.pointee, event.event_id != MPV_EVENT_NONE else { break }
            switch event.event_id {
            case MPV_EVENT_FILE_LOADED: state = .playing; onEvent?(.tracksChanged)
            case MPV_EVENT_END_FILE:
                let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if end?.reason == MPV_END_FILE_REASON_ERROR {
                    let msg = String(cString: mpv_error_string(end?.error ?? 0))
                    state = .failed(msg)
                    onEvent?(.decoderTrouble(msg))
                } else if end?.reason == MPV_END_FILE_REASON_EOF {
                    state = .ended
                }
            case MPV_EVENT_LOG_MESSAGE:
                if let m = event.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee,
                   let prefix = m.prefix.map({ String(cString: $0) }), prefix.contains("vd") || prefix.contains("hwdec") {
                    onEvent?(.decoderTrouble(String(cString: m.text)))
                }
            case MPV_EVENT_SHUTDOWN: return
            default: break
            }
        }
    }

    private func destroy() {
        timer?.invalidate(); timer = nil
        if let mpv { mpv_terminate_destroy(mpv) }
        mpv = nil
    }

    private func command(_ args: [String]) {
        guard let mpv else { return }
        var cargs = args.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        cargs.withUnsafeMutableBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) {
                _ = mpv_command(mpv, $0)
            }
        }
    }

    private func getDouble(_ name: String) -> Double? {
        guard let mpv else { return nil }
        var v = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &v) >= 0 ? v : nil
    }
    private func getInt(_ name: String) -> Int? {
        guard let mpv else { return nil }
        var v: Int64 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_INT64, &v) >= 0 ? Int(v) : nil
    }
    private func getFlag(_ name: String) -> Bool? {
        guard let mpv else { return nil }
        var v: Int32 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &v) >= 0 ? v != 0 : nil
    }
    private func getString(_ name: String) -> String? {
        guard let mpv, let c = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(c) }
        return String(cString: c)
    }
    private func setFlag(_ name: String, _ value: Bool) {
        guard let mpv else { return }
        var v: Int32 = value ? 1 : 0
        mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &v)
    }
    private func setString(_ name: String, _ value: String) {
        guard let mpv else { return }
        mpv_set_property_string(mpv, name, value)
    }
}
#else
import PlayerKit

/// The FFmpeg engine needs MPVKit, which is linked on tvOS and iOS only.
public enum FFmpegEngine {
    @MainActor public static func register() {}
}
#endif
