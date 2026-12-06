import AVFoundation
import Foundation
#if os(tvOS)
import AVKit
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A view whose backing layer is an `AVPlayerLayer`.
public final class PlayerLayerView: PlatformView {
    #if canImport(UIKit)
    public override class var layerClass: AnyClass { AVPlayerLayer.self }
    public var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    #else
    public let playerLayer = AVPlayerLayer()
    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = playerLayer
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    #endif
}

/// AVFoundation backend for HLS and MP4/MOV. Always decodes in hardware (AVFoundation can't turn that off).
@MainActor
public final class AVPlayerEngine: PlayerEngine {
    public let kind: EngineKind = .avPlayer
    public let player = AVPlayer()
    private let layerView = PlayerLayerView()
    public var view: PlatformView { layerView }
    public var playerLayer: AVPlayerLayer { layerView.playerLayer }

    public private(set) var state: PlaybackState = .idle { didSet { if state != oldValue { onEvent?(.state(state)) } } }
    public var onEvent: ((PlayerEvent) -> Void)?

    private var item: PlayerItem?
    private var observations: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    private var notifications: [NSObjectProtocol] = []
    private var lastDropped = 0
    private var settings = PlayerSettings()
    /// MKV played natively: remuxed to HLS on 127.0.0.1 (see `MKVRemux`).
    private var mkvSession: MKVRemuxSession?
    /// MP4 whose HEVC is labelled hev1/dvhe: served with the label fixed (see `MP4SampleEntryFix`).
    private var patchLoader: PatchingResourceLoader?
    private var loadToken = UUID()
    /// "H.264 High 10 (10-bit)" and so on, for the stats overlay and the black-picture message.
    private var videoCodecName: String?
    private var videoDetails: [String] = []
    private var videoDecodable = true
    private var hasVideo = false
    private var playingTicks = 0
    private var reportedBlackPicture = false

    public init() {
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        #if canImport(UIKit)
        layerView.backgroundColor = .black
        #endif
    }

    public func setVideoFill(_ fill: Bool) {
        playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }

    public var position: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? t : 0
    }

    public var duration: Double? {
        guard let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 else { return nil }
        return d
    }

    public func load(_ item: PlayerItem, choice: EngineChoice, settings: PlayerSettings, startAt: Double?) {
        load(item, settings: settings, startAt: startAt, mkvAudioTrack: nil)
    }

    private func load(_ item: PlayerItem, settings: PlayerSettings, startAt: Double?, mkvAudioTrack: Int?) {
        stopObserving()
        selectionGroups.removeAll()
        mkvSession?.close()
        mkvSession = nil
        patchLoader?.close()
        patchLoader = nil
        self.item = item
        self.settings = settings
        state = .loading
        let token = UUID()
        loadToken = token

        if !item.isLive, ["mp4", "m4v", "mov"].contains(item.container.lowercased()) {
            // Look first for an HEVC label Apple's player refuses (a quick read of the file's index).
            preloaded.removeAll()
            Task { [weak self] in
                let fixed = await MP4SampleEntryFix.fixedAsset(for: item.url, headers: item.headers)
                guard let self, self.loadToken == token else { fixed?.1.close(); return }
                self.patchLoader = fixed?.1
                self.start(fixed?.0 ?? Self.makeAsset(item), item: item, settings: settings, startAt: startAt)
            }
            return
        }
        guard item.container == "mkv" else {
            let asset = preloaded.removeValue(forKey: item.url) ?? Self.makeAsset(item)
            preloaded.removeAll()
            start(asset, item: item, settings: settings, startAt: startAt)
            return
        }
        // MKV: repackage H.264/HEVC + AAC/AC-3/E-AC-3 as HLS so Apple's player (and hardware decoder) can play it.
        Task { [weak self] in
            do {
                let session = try await MKVRemux.open(url: item.url, headers: item.headers, audioTrack: mkvAudioTrack)
                guard let self, self.loadToken == token else { session.close(); return }
                self.mkvSession = session
                self.start(AVURLAsset(url: session.playlistURL), item: item, settings: settings, startAt: startAt)
            } catch {
                guard let self, self.loadToken == token else { return }
                self.state = .failed(error.localizedDescription)
                self.onEvent?(.decoderTrouble(error.localizedDescription))
            }
        }
    }

    private func start(_ asset: AVURLAsset, item: PlayerItem, settings: PlayerSettings, startAt: Double?) {
        let playerItem = AVPlayerItem(asset: asset)
        videoCodecName = nil
        videoDetails = []
        videoDecodable = true
        hasVideo = false
        playingTicks = 0
        reportedBlackPicture = false
        let token = loadToken
        Task { [weak self] in
            let info = await VideoCodecInfo.load(from: asset)
            guard let self, self.loadToken == token, let info else { return }
            self.hasVideo = true
            self.videoCodecName = info.name
            self.videoDetails = info.details
            self.videoDecodable = info.decodable
        }
        if item.isLive {
            playerItem.preferredForwardBufferDuration = TimeInterval(settings.liveBufferSeconds)
            player.automaticallyWaitsToMinimizeStalling = settings.liveBufferSeconds >= 3
        } else {
            playerItem.preferredForwardBufferDuration = 0
            player.automaticallyWaitsToMinimizeStalling = true
        }
        applySubtitleStyle(to: playerItem, settings: settings)
        observe(playerItem)
        player.replaceCurrentItem(with: playerItem)

        #if os(tvOS)
        if settings.matchFrameRateAndRange {
            Task { [weak self] in
                // Match frame rate and dynamic range on the TV (AVDisplayManager).
                if let criteria = try? await asset.load(.preferredDisplayCriteria), let manager = self?.displayManager {
                    manager.preferredDisplayCriteria = criteria
                }
            }
        }
        #endif

        if let startAt, startAt > 0 {
            player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .positiveInfinity)
        }
        player.play()
    }

    private var preloaded: [URL: AVURLAsset] = [:]

    static func makeAsset(_ item: PlayerItem) -> AVURLAsset {
        var options: [String: Any] = [:]
        if !item.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = item.headers }
        return AVURLAsset(url: item.url, options: options)
    }

    public func preload(_ items: [PlayerItem]) {
        for item in items.prefix(2) where preloaded[item.url] == nil && item.container != "mkv" {
            let asset = Self.makeAsset(item)
            preloaded[item.url] = asset
            Task { _ = try? await asset.load(.isPlayable) }
        }
    }

    public func play() { player.play() }
    public func pause() { player.pause() }

    public func stop() {
        loadToken = UUID()
        player.pause()
        stopObserving()
        mkvSession?.close()
        mkvSession = nil
        patchLoader?.close()
        patchLoader = nil
        player.replaceCurrentItem(with: nil)
        preloaded.removeAll()
        #if os(tvOS)
        displayManager?.preferredDisplayCriteria = nil
        #endif
        state = .idle
    }

    public func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }

    #if os(tvOS)
    /// Frame-rate and dynamic-range matching. `avDisplayManager` is missing in some environments
    /// (the tvOS simulator raises "unrecognized selector"), so check before using it.
    private var displayManager: AVDisplayManager? {
        guard let window = layerView.window, window.responds(to: NSSelectorFromString("avDisplayManager")) else { return nil }
        return window.avDisplayManager
    }
    #endif

    // MARK: Tracks

    private var selectionGroups: [MediaTrack.Kind: AVMediaSelectionGroup] = [:]

    private func group(_ kind: MediaTrack.Kind) -> AVMediaSelectionGroup? { selectionGroups[kind] }

    /// Loads the audio and subtitle groups once the item is ready.
    private func loadSelectionGroups(for asset: AVAsset) {
        Task { [weak self] in
            let audio = try? await asset.loadMediaSelectionGroup(for: .audible)
            let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard let self else { return }
            self.selectionGroups[.audio] = audio
            self.selectionGroups[.subtitle] = legible
            self.onEvent?(.tracksChanged)
        }
    }

    public func tracks(_ kind: MediaTrack.Kind) -> [MediaTrack] {
        // A remuxed MKV carries one audio track at a time; the others are offered from the MKV itself.
        if kind == .audio, let session = mkvSession {
            let playable = session.audioTracks.filter(\.isSupported)
            guard playable.count > 1 else { return [] }
            return playable.map {
                MediaTrack(id: "mkv:\($0.id)", kind: .audio, title: $0.title, language: $0.language,
                           isSelected: $0.id == session.selectedAudioTrack)
            }
        }
        guard let group = group(kind), let item = player.currentItem else { return [] }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        return group.options.enumerated().map { i, opt in
            MediaTrack(id: "\(i)", kind: kind, title: opt.displayName,
                       language: opt.extendedLanguageTag ?? opt.locale?.identifier, isSelected: opt == selected)
        }
    }

    public func select(_ track: MediaTrack?, kind: MediaTrack.Kind) {
        if kind == .audio, let track, track.id.hasPrefix("mkv:"), let number = Int(track.id.dropFirst(4)), let current = self.item {
            // Switch MKV audio by remuxing again with the other track, from the same position.
            load(current, settings: settings, startAt: position, mkvAudioTrack: number)
            onEvent?(.tracksChanged)
            return
        }
        guard let group = group(kind), let item = player.currentItem else { return }
        if let track, let i = Int(track.id), i < group.options.count {
            item.select(group.options[i], in: group)
        } else if kind == .subtitle {
            item.select(nil, in: group)
        }
        onEvent?(.tracksChanged)
    }

    /// AVPlayer has no audio delay control; the setting applies to the FFmpeg engine.
    public func setAudioDelay(_ seconds: Double) {}

    public func stats() -> PlaybackStats {
        let event = player.currentItem?.accessLog()?.events.last
        let size = player.currentItem?.presentationSize ?? .zero
        let fps = player.currentItem?.tracks.first { $0.assetTrack?.mediaType == .video }?.currentVideoFrameRate
        var extra = videoDetails
        if let e = player.currentItem?.errorLog()?.events.last {
            extra.append("Last error: \(e.errorDomain) \(e.errorStatusCode)\(e.errorComment.map { " – \($0)" } ?? "")")
        }
        if let e = player.currentItem?.error as NSError? {
            extra.append("Item error: \(e.domain) \(e.code) \(e.localizedDescription)")
        }
        var stats = PlaybackStats(
            engine: .avPlayer,
            decoder: "VideoToolbox (hardware)",
            videoCodec: videoCodecName,
            resolution: size.width > 0 ? "\(Int(size.width))×\(Int(size.height))" : nil,
            frameRate: fps.map(Double.init).flatMap { $0 > 0 ? $0 : nil },
            droppedFrames: max(0, event?.numberOfDroppedVideoFrames ?? 0),
            bitrate: event.flatMap { $0.indicatedBitrate > 0 ? $0.indicatedBitrate : ($0.observedBitrate > 0 ? $0.observedBitrate : nil) })
        stats.extra = extra
        return stats
    }

    /// Apple's player plays the sound of a film whose picture it can't decode and shows black, without an
    /// error. After a few seconds of playing with no frames, say so (once per item).
    private func checkPictureDecodes() {
        guard hasVideo, !reportedBlackPicture, player.timeControlStatus == .playing,
              let item = player.currentItem else { return }
        playingTicks += 1
        guard playingTicks >= 5 else { return }
        let fps = item.tracks.first { $0.assetTrack?.mediaType == .video }?.currentVideoFrameRate ?? 0
        guard !videoDecodable || item.presentationSize == .zero || fps <= 0 else { return }
        reportedBlackPicture = true
        let codec = videoCodecName ?? "an unknown format"
        onEvent?(.videoUndecodable("This film's picture is \(codec), which Apple's player can't show on this device, so only the sound plays. Turn on Stats overlay for the details."))
    }

    // MARK: Observation

    private func observe(_ playerItem: AVPlayerItem) {
        observations.append(playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            MainActor.assumeIsolated {
                guard let self else { return }
                if status == .failed {
                    self.state = .failed(message ?? "Playback failed")
                    self.onEvent?(.decoderTrouble(message ?? "AVPlayer item failed"))
                } else if status == .readyToPlay {
                    self.loadSelectionGroups(for: item.asset)
                }
            }
        })
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            MainActor.assumeIsolated {
                guard let self else { return }
                if case .failed = self.state { return }
                switch status {
                case .playing: self.state = .playing
                case .paused: if self.state != .ended { self.state = .paused }
                case .waitingToPlayAtSpecifiedRate: self.state = .buffering
                @unknown default: break
                }
            }
        })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onEvent?(.time(position: self.position, duration: self.duration))
                self.checkPictureDecodes()
            }
        }
        notifications.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                                    object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.state = .ended }
        })
        notifications.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                    object: playerItem, queue: .main) { [weak self] note in
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            MainActor.assumeIsolated { self?.onEvent?(.decoderTrouble(err ?? "Failed to play to end")) }
        })
    }

    private func stopObserving() {
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        notifications.removeAll()
    }

    private func applySubtitleStyle(to item: AVPlayerItem, settings: PlayerSettings) {
        #if os(tvOS) || os(iOS)
        guard settings.subtitleScale != 1 || settings.subtitleColorHex.uppercased() != "#FFFFFF" else { return }
        var attrs: [String: Any] = [
            kCMTextMarkupAttribute_RelativeFontSize as String: 100 * settings.subtitleScale,
        ]
        if let argb = Self.argb(hex: settings.subtitleColorHex) {
            attrs[kCMTextMarkupAttribute_ForegroundColorARGB as String] = argb
        }
        if let rule = AVTextStyleRule(textMarkupAttributes: attrs) { item.textStyleRules = [rule] }
        #endif
    }

    static func argb(hex: String) -> [Double]? {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return [1, Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255]
    }
}
