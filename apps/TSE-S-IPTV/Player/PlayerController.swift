import AVFoundation
import CatalogStore
import Foundation
import MediaPlayer
import Observation
import PlayerKit
import RecordKit
import UIKit
import XtreamKit

/// Runs one playback session: picks the engine and decoder, switches between hardware and software
/// decoding when one fails or never starts, zaps between channels, saves resume points and starts recordings.
@MainActor
@Observable
final class PlayerController {
    enum Panel: Equatable { case none, channels, options }

    let model: AppModel
    private(set) var request: PlaybackRequest
    private(set) var engine: PlayerEngine?
    private(set) var state: PlaybackState = .idle
    private(set) var position: Double = 0
    private(set) var duration: Double?
    private(set) var title = ""
    private(set) var subtitle: String?
    private(set) var nowNext: (now: EPGProgramme?, next: EPGProgramme?) = (nil, nil)
    private(set) var channels: [LiveStream] = []
    private(set) var channelIndex: Int?
    private(set) var audioTracks: [MediaTrack] = []
    private(set) var subtitleTracks: [MediaTrack] = []
    private(set) var statsLines: [String] = []
    private(set) var decoderOverride: DecoderOverride = .default
    var panel: Panel = .none { didSet { if panel != oldValue { onPanelChange?() } } }
    var infoVisible = true
    var toast: String?

    /// The view controller swaps in the new engine view when the engine changes.
    var onEngineChange: (() -> Void)?
    var onPanelChange: (() -> Void)?

    private var item: PlayerItem?
    private var choice = EngineChoice(engine: .avPlayer, hwdec: .videotoolbox)
    private var monitor = FallbackMonitor()
    private var switcher = DecoderSwitcher()
    /// True from deciding to switch decoder until the new one has loaded, so a burst of errors switches once.
    private var switching = false
    /// Paused by the user before anything played: not a stall.
    private var userPaused = false
    /// Set when nothing is left to try: the error stays up until the next load.
    private var gaveUp = false
    private var statsTimer: Timer?
    private var hideInfoTask: Task<Void, Never>?
    private var lastSaved = Date.distantPast
    private var playingSince: Date?
    private var playedSeconds: Double = 0
    private var startedAt: Double?
    /// Set while the account's only free connection is recording this channel and the player follows the
    /// recording file instead of the provider (see `record()`).
    private var relay: (streamID: Int, itemID: String, session: GrowingRecordingSession)?
    private var returningToLive = false
    /// Serves a local MPEG-TS recording as HLS over the local server, as the relay does (see `localTSItem`).
    private var localSession: GrowingRecordingSession?
    private var closed = false

    init(model: AppModel, request: PlaybackRequest) {
        self.model = model
        self.request = request
        if case .live(let ch, let list) = request.content {
            channels = list.isEmpty ? [ch] : list
            channelIndex = channels.firstIndex { $0.id == ch.id } ?? 0
        }
    }

    var isLive: Bool { item?.isLive ?? false }
    var currentChannel: LiveStream? { channelIndex.map { channels[$0] } }
    var canRecord: Bool { AppConfig.recordingEnabled && currentChannel != nil }
    var isRecordingCurrent: Bool { currentChannel.map { model.recordings.isRecording(streamID: $0.id) } ?? false }
    /// Watching from the recording, a few seconds behind live, because the recording holds the only connection.
    var isWatchingFromRecording: Bool { relay != nil }

    // MARK: Lifecycle

    func start() async {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        setUpRemoteCommands()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        await load()
        if request.recordOnStart { record() }
    }

    func close() {
        closed = true
        saveProgress(force: true)
        statsTimer?.invalidate()
        hideInfoTask?.cancel()
        engine?.stop()
        engine = nil
        relay?.session.close()  // the recording itself carries on
        relay = nil
        localSession?.close()
        localSession = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if case .local(let m) = request.content, let d = duration, d > 0, position / d > 0.9 {
            Task { await model.library.update(id: m.id) { $0.watched = true } }
        }
        model.nowPlaying = nil
        model.updateTopShelf()
    }

    // MARK: Loading

    /// - Parameter switchTo: set when switching decoder for the same item; nil for a new item or a manual change.
    private func load(switchTo: DecoderSide? = nil) async {
        guard let (newItem, start) = await makeItem() else {
            state = .failed("Not signed in to a provider.")
            return
        }
        item = newItem
        title = newItem.title
        subtitle = newItem.subtitle
        startedAt = start

        decoderOverride = decoderOverrideKey.map { ChannelDecoderOverrides(defaults: AppConfig.defaults).override(forKey: $0) } ?? .default
        let key = newItem.decoderKey ?? newItem.url.absoluteString
        choice = DecoderPolicy.choose(container: newItem.container, videoCodec: newItem.videoCodec, settings: model.playerSettings,
                                      override: decoderOverride,
                                      session: switchTo?.asOverride ?? SessionFallbacks.shared.side(for: key))
        if choice.softwareUnavailable {
            toast = "Software decoding needs the FFmpeg engine, which isn't in this version. Using hardware."
        }
        // Apple's player can't open a .ts recording itself: give it the recording as HLS (the FFmpeg engine reads the file).
        var playItem = newItem
        if choice.engine == .avPlayer, case .local(let m) = request.content, m.fileExtension.lowercased() == "ts" {
            guard let hls = await localTSURL(for: m), !closed else {
                if !closed { state = .failed("This recording has no video yet.") }
                return
            }
            playItem.url = hls
        }
        if engine?.kind != choice.engine || engine == nil {
            engine?.stop()
            let e = PlayerEngineFactory.make(choice.engine)
            e.onEvent = { [weak self] event in self?.handle(event) }
            engine = e
            onEngineChange?()
        }
        monitor.reset()
        if switchTo == nil { switcher.reset() }
        switcher.loaded(choice.side, at: ProcessInfo.processInfo.systemUptime)
        switching = false
        userPaused = false
        gaveUp = false
        playedSeconds = 0
        engine?.load(playItem, choice: choice, settings: model.playerSettings, startAt: start)
        updateNowPlaying()
        showInfo()

        if let ch = currentChannel {
            model.catalog()?.saveProgress(kind: .live, itemID: ch.id, title: ch.name, imageURL: ch.iconURL, position: 0, duration: 0)
            nowNext = await model.loadNowNext(for: ch)
            subtitle = Format.programme(nowNext.now, use24Hour: model.interface.use24HourClock)
            updateNowPlaying()
            preloadNeighbours()
        }
    }

    /// Builds the URL and metadata for the request, and where to start.
    private func makeItem() async -> (PlayerItem, Double?)? {
        let headers = ["User-Agent": model.network.userAgent]
        let lib = model.catalog()
        switch request.content {
        case .local(let m):
            let url = model.library.fileURL(for: m)
            return (PlayerItem(url: url, title: m.title, subtitle: m.channelName ?? m.subtitle, artworkURL: m.artworkURL,
                               isLive: false, decoderKey: "local:\(m.id)"), nil)
        default: break
        }
        guard let client = model.client else { return nil }
        switch request.content {
        case .live:
            guard let ch = currentChannel else { return nil }
            if let relay, relay.streamID == ch.id {
                return (PlayerItem(url: relay.session.playlistURL, title: ch.name, artworkURL: ch.iconURL, isLive: true,
                                   decoderKey: "live:\(ch.id)"), nil)
            }
            let url = client.urls.live(streamID: ch.id, userInfo: model.userInfo)
            return (PlayerItem(url: url, title: ch.name, artworkURL: ch.iconURL, isLive: true, headers: headers,
                               decoderKey: "live:\(ch.id)"), nil)
        case .catchUp(let ch, let p):
            let tz = await client.serverTimeZone
            let url = client.urls.catchUp(programme: p, streamID: ch.id, serverTimeZone: tz)
            return (PlayerItem(url: url, title: p.title, subtitle: "\(ch.name) · catch-up", artworkURL: ch.iconURL,
                               isLive: false, headers: headers, decoderKey: "live:\(ch.id)"), nil)
        case .film(let f):
            let url = client.urls.movie(streamID: f.id, containerExtension: f.containerExtension)
            return (PlayerItem(url: url, title: f.name, artworkURL: f.posterURL, isLive: false, headers: headers,
                               decoderKey: "movie:\(f.id)"), lib?.resumePosition(kind: .movie, itemID: f.id))
        case .episode(let ep, _, let seriesName, let art):
            let url = client.urls.episode(id: ep.id, containerExtension: ep.containerExtension)
            let sub = ep.season > 0 ? String(format: "S%02dE%02d · %@", ep.season, ep.episodeNumber, ep.title) : ep.title
            return (PlayerItem(url: url, title: seriesName, subtitle: sub, artworkURL: ep.imageURL ?? art, isLive: false,
                               headers: headers, decoderKey: "episode:\(ep.id)"), lib?.resumePosition(kind: .series, itemID: ep.id))
        case .local:
            return nil
        }
    }

    /// Apple's player can't open a bare MPEG-TS file, and it won't play HLS from a file:// playlist either:
    /// it waits forever without an error. So a .ts recording is cut into segments and served over the local
    /// HLS server, like a recording being watched while it's written. A recording still in progress grows.
    private func localTSURL(for m: MediaItem) async -> URL? {
        if let localSession { return localSession.playlistURL }  // a decoder switch reloads the same item
        let recordings = model.recordings
        let id = m.id
        do {
            let session = try await GrowingRecording.open(fileURL: model.library.fileURL(for: m), timeout: .seconds(10)) {
                await MainActor.run { recordings.active[id] == nil }
            }
            guard !closed else { session.close(); return nil }
            localSession = session
            return session.playlistURL
        } catch {
            return nil  // no video in the file yet
        }
    }

    // MARK: Events

    private func handle(_ event: PlayerEvent) {
        switch event {
        case .state(let s):
            #if DEBUG && os(tvOS)
            // UI tests can't swipe on the remote's touch surface: this opens the options panel instead.
            if s == .playing, panel == .none, !isLive,
               ProcessInfo.processInfo.arguments.contains("--ui-test-open-options") { panel = .options }
            #endif
            if gaveUp { return }
            state = s
            if s == .playing { playingSince = playingSince ?? Date() } else if let since = playingSince {
                playedSeconds += Date().timeIntervalSince(since); playingSince = nil
            }
            if s == .ended && !isLive { saveProgress(force: true) }
            updateNowPlaying()
        case .time(let pos, let dur):
            position = pos
            duration = dur
            saveProgress(force: false)
        case .decoderTrouble(let message):
            // mpv also reports decoder warnings while software decoding copes; only a real failure counts there.
            var failed = false
            if case .failed = engine?.state { failed = true }
            if choice.side == .hardware || failed { switchDecoder(reason: message) }
        case .videoUndecodable(let message):
            // With FFmpeg (Apple TV full version) software decoding can show it; otherwise say why it's black.
            if DecoderPolicy.ffmpegAvailable && model.playerSettings.fallBackToSoftware {
                switchDecoder(reason: message)
            } else {
                toast = message
            }
        case .tracksChanged:
            // mpv reports track changes often; redrawing the options for an unchanged list makes them lag.
            let audio = engine?.tracks(.audio) ?? []
            let subtitles = engine?.tracks(.subtitle) ?? []
            if audio != audioTracks { audioTracks = audio }
            if subtitles != subtitleTracks { subtitleTracks = subtitles }
        }
    }

    /// Restarts on the other decoder (hardware ↔ software) when the decoder errors, drops more than 30% of
    /// frames for 5 seconds, or nothing plays within 15 seconds. Each side is tried once per item, and the
    /// side that took over is remembered for this session.
    private func switchDecoder(reason: String, stalled: Bool = false) {
        guard !switching else { return }
        guard model.playerSettings.fallBackToSoftware,
              let next = switcher.next(after: choice.side, softwareAvailable: DecoderPolicy.ffmpegAvailable),
              let key = item?.decoderKey ?? item?.url.absoluteString else {
            // Nothing left to try. A stall would otherwise stay blank. After both decoders, the engine's own
            // error ("loading failed") says less than ours; with only one tried, its message is kept
            // (e.g. "This film uses VP9 video…" in the App Store app).
            if stalled || (switcher.triedBoth && !switcher.started) { giveUp() }
            return
        }
        switching = true
        SessionFallbacks.shared.set(next.asOverride, for: key)
        toast = "Switched to \(next == .software ? "software" : "hardware") decoding\(isLive ? " for this channel" : "")"
        let resumeAt = isLive ? nil : position
        Task {
            await load(switchTo: next)
            if let resumeAt, resumeAt > 0 { engine?.seek(to: resumeAt) }
        }
    }

    private func giveUp() {
        gaveUp = true
        // Not straight away: this can run inside the engine's own event callback (mpv is mid-way through
        // its event loop), and stopping there frees mpv underneath it.
        DispatchQueue.main.async { [weak self] in self?.engine?.stop() }
        state = .failed(switcher.triedBoth
            ? "Nothing played with hardware or software decoding. Check your internet connection, and your VPN if you use one, then try again."
            : "Nothing played within \(Int(switcher.startTimeout)) seconds. Check your internet connection, and your VPN if you use one, then try again.")
    }

    private func tick() {
        guard let engine else { return }
        returnToLiveIfRecordingEnded()
        let stats = engine.stats()
        if model.playerSettings.showStatsOverlay { statsLines = stats.lines } else if !statsLines.isEmpty { statsLines = [] }
        let now = ProcessInfo.processInfo.systemUptime
        var failed = false
        if case .failed = state { failed = true }
        if !switching && !userPaused && !failed && !gaveUp && switcher.check(position: engine.position, at: now) {
            switchDecoder(reason: "Nothing played", stalled: true)
            return
        }
        guard state == .playing, !switching else { return }
        let elapsed = playedSeconds + (playingSince.map { Date().timeIntervalSince($0) } ?? 0)
        let total = stats.totalFrames > 0 ? stats.totalFrames : Int(elapsed * (stats.frameRate ?? 25))
        if monitor.add(.init(time: elapsed, totalFrames: total, droppedFrames: stats.droppedFrames)) {
            switchDecoder(reason: "Too many dropped frames")
        }
        updateNowPlayingTime()
    }

    // MARK: Controls

    func togglePlay() {
        if state == .playing {
            engine?.pause()
            userPaused = true
        } else {
            engine?.play()
            if userPaused { switcher.restartClock(at: ProcessInfo.processInfo.systemUptime) }
            userPaused = false
        }
        showInfo()
    }

    func seek(to seconds: Double) {
        engine?.seek(to: seconds)
        position = seconds
        showInfo()
    }

    #if os(iOS)
    /// Set by the touch player when the current engine can go into Picture in Picture.
    var canPictureInPicture = false
    var togglePictureInPicture: (() -> Void)?

    /// iPhone: the player turns to landscape (full screen) and the full-screen button turns it back.
    /// Set by the touch player, which also says whether this device can (iPhone only: iPadOS turns only with the iPad).
    var canRotate = false
    var isLandscape = false
    var wantsLandscape = true
    var toggleFullScreen: (() -> Void)?

    /// Zoom the picture to fill the screen in landscape, cropping the edges. Remembered between plays.
    var videoFill = AppConfig.defaults.bool(forKey: "player.videoFill") {
        didSet {
            AppConfig.defaults.set(videoFill, forKey: "player.videoFill")
            applyVideoFill?()
        }
    }
    var applyVideoFill: (() -> Void)?
    #endif

    func skip(forward: Bool) {
        let step = Double(model.playerSettings.skipSeconds)
        engine?.seek(by: forward ? step : -step)
        showInfo()
    }

    /// Channel up/down, wrapping around the list.
    func zap(by delta: Int) {
        guard let i = channelIndex, channels.count > 1, !blockedByRelay() else { return }
        saveProgress(force: true)
        channelIndex = (i + delta + channels.count) % channels.count
        Task { await load() }
    }

    func selectChannel(_ ch: LiveStream) {
        panel = .none
        guard let i = channels.firstIndex(where: { $0.id == ch.id }), i != channelIndex, !blockedByRelay() else { return }
        channelIndex = i
        Task { await load() }
    }

    /// While the recording holds the only connection, another channel can't be opened.
    private func blockedByRelay() -> Bool {
        guard relay != nil else { return false }
        toast = "The recording is using your only free connection. Stop recording (double-press Play/Pause) to change channel."
        return true
    }

    func select(_ track: MediaTrack?, kind: MediaTrack.Kind) {
        engine?.select(track, kind: kind)
    }

    /// Where the hardware/software choice is kept: per channel, film, episode or recording.
    private var decoderOverrideKey: String? {
        if let ch = currentChannel { return String(ch.id) }
        return item?.decoderKey
    }

    /// "Decoder for this channel", "…this film" and so on.
    var decoderOverrideTitle: String {
        if currentChannel != nil { return "Decoder for this channel" }
        switch item?.decoderKey?.split(separator: ":").first {
        case "movie": return "Decoder for this film"
        case "episode": return "Decoder for this episode"
        case "local": return "Decoder for this recording"
        default: return "Decoder"
        }
    }

    var canChooseDecoder: Bool { decoderOverrideKey != nil }

    func setDecoder(_ value: DecoderOverride) {
        guard let key = decoderOverrideKey else { return }
        ChannelDecoderOverrides(defaults: AppConfig.defaults).set(value, forKey: key)
        decoderOverride = value
        let resumeAt = isLive ? nil : position
        Task {
            await load()
            if let resumeAt, resumeAt > 0 { engine?.seek(to: resumeAt) }
        }
    }

    func setAudioDelay(_ seconds: Double) {
        model.playerSettings.audioDelaySeconds = seconds
        engine?.setAudioDelay(seconds)
    }

    func toggleStats() { model.playerSettings.showStatsOverlay.toggle() }

    /// Instant record (double Play/Pause or long-press Select).
    func record() {
        guard AppConfig.recordingEnabled else { return }
        guard let ch = currentChannel else {
            toast = "Recording works on live channels. Use Download for films and episodes."
            return
        }
        if let active = model.recordings.active.values.first(where: { $0.streamID == ch.id }) {
            model.recordings.stopRecording(itemID: active.itemID)
            toast = relay == nil ? "Recording stopped" : "Recording stopped. Going back to live…"
            return
        }
        guard let client = model.client else { return }
        Task {
            // Is there a connection to spare for the recorder? If not, the player gives up its own.
            var spare = true
            do { try await client.ensureConnectionsAvailable(additional: 1) } catch XtreamError.connectionLimitReached {
                spare = false
            } catch {
                // Couldn't check (the panel didn't answer): try with a separate connection anyway.
            }
            if spare {
                do {
                    _ = try await model.recordings.startRecording(client: client, stream: ch, programme: nowNext.now, checkConnections: false)
                    toast = "Recording \(nowNext.now?.title ?? ch.name)"
                } catch {
                    toast = error.localizedDescription
                }
            } else {
                await recordOnSharedConnection(ch, client: client)
            }
        }
    }

    /// The account has no connection to spare: stop the provider stream, record on its connection, and play
    /// the recording as it's written, a few seconds behind live. Pause and rewind work over the whole recording.
    private func recordOnSharedConnection(_ ch: LiveStream, client: XtreamClient) async {
        toast = "All your connections are in use, so you'll watch from the recording, a few seconds behind live."
        engine?.stop()  // frees the connection for the recorder
        state = .loading
        do {
            let item = try await model.recordings.startRecording(client: client, stream: ch, programme: nowNext.now, checkConnections: false)
            let recordings = model.recordings
            let itemID = item.id
            // The panel can take a few seconds to free the player's connection; the recorder retries meanwhile.
            let session = try await GrowingRecording.open(fileURL: model.library.fileURL(for: item), timeout: .seconds(45)) {
                await MainActor.run { recordings.active[itemID] == nil }
            }
            guard currentChannel?.id == ch.id, engine != nil else { session.close(); return }
            relay = (ch.id, itemID, session)
            await load()
            toast = "Recording \(nowNext.now?.title ?? ch.name)"
        } catch {
            relay = nil
            toast = "Couldn't record: \(error.localizedDescription)"
            await load()
        }
    }

    /// When a shared-connection recording ends, go back to the live stream, but only once the provider
    /// agrees the connection is free (panels go on counting a closed connection for a while). Until then
    /// the recording keeps playing to its end.
    private func returnToLiveIfRecordingEnded() {
        guard let r = relay, !returningToLive, model.recordings.active[r.itemID] == nil, let client = model.client else { return }
        returningToLive = true
        Task {
            defer { returningToLive = false }
            let deadline = Date().addingTimeInterval(60)
            while Date() < deadline {
                if (try? await client.ensureConnectionsAvailable(additional: 1)) != nil { break }
                try? await Task.sleep(for: .seconds(2))
                guard engine != nil, relay?.itemID == r.itemID else { return }  // closed, or recording again
            }
            guard engine != nil, relay?.itemID == r.itemID else { return }
            relay = nil
            r.session.close()
            if currentChannel?.id == r.streamID { await load() }
        }
    }

    func showInfo() {
        infoVisible = true
        hideInfoTask?.cancel()
        hideInfoTask = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled && panel == .none { infoVisible = false }
        }
    }

    // MARK: Resume points

    private func saveProgress(force: Bool) {
        guard force || Date().timeIntervalSince(lastSaved) > 10, let lib = model.catalog(), position > 0 else { return }
        lastSaved = Date()
        switch request.content {
        case .film(let f):
            lib.saveProgress(kind: .movie, itemID: f.id, title: f.name, imageURL: f.posterURL,
                             containerExtension: f.containerExtension, position: position, duration: duration ?? 0)
        case .episode(let ep, let sid, let name, let art):
            lib.saveProgress(kind: .series, itemID: ep.id, title: name, subtitle: subtitle, imageURL: ep.imageURL ?? art,
                             seriesID: sid, containerExtension: ep.containerExtension, position: position, duration: duration ?? 0)
        default: break
        }
    }

    // MARK: Zapping

    /// Pre-opens the previous and next channel when the account has connections to spare.
    private func preloadNeighbours() {
        guard let i = channelIndex, channels.count > 2, let client = model.client, let info = model.userInfo,
              info.maxConnections - info.activeConnections >= 3 else { return }
        let neighbours = [channels[(i + 1) % channels.count], channels[(i - 1 + channels.count) % channels.count]]
        engine?.preload(neighbours.map {
            PlayerItem(url: client.urls.live(streamID: $0.id, userInfo: info), title: $0.name, isLive: true,
                       headers: ["User-Agent": model.network.userAgent])
        })
    }

    // MARK: Now Playing

    private func updateNowPlaying() {
        var info: [String: Any] = [MPMediaItemPropertyTitle: title, MPNowPlayingInfoPropertyIsLiveStream: isLive]
        if let subtitle { info[MPMediaItemPropertyArtist] = subtitle }
        if let duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = state == .playing ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlayingTime() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
    }

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in if self?.state != .playing { self?.togglePlay() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in if self?.state == .playing { self?.togglePlay() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        c.skipForwardCommand.preferredIntervals = [NSNumber(value: model.playerSettings.skipSeconds)]
        c.skipBackwardCommand.preferredIntervals = [NSNumber(value: model.playerSettings.skipSeconds)]
        c.skipForwardCommand.addTarget { [weak self] _ in self?.skip(forward: true); return .success }
        c.skipBackwardCommand.addTarget { [weak self] _ in self?.skip(forward: false); return .success }
    }
}
