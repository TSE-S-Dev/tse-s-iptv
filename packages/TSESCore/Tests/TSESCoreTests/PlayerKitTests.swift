import Foundation
import Testing
@testable import PlayerKit

@Suite("Decoder policy")
struct DecoderPolicyTests {
    let s = PlayerSettings()

    @Test func autoSendsHLSAndMP4ToAVPlayerInHardware() {
        let c = DecoderPolicy.choose(container: "m3u8", videoCodec: nil, settings: s, ffmpegAvailable: true)
        #expect(c == EngineChoice(engine: .avPlayer, hwdec: .videotoolbox))
        #expect(DecoderPolicy.choose(container: "mp4", videoCodec: "hevc", settings: s, ffmpegAvailable: true).engine == .avPlayer)
    }

    @Test func autoSendsTSAndMKVToFFmpeg() {
        let ts = DecoderPolicy.choose(container: "ts", videoCodec: "h264", settings: s, ffmpegAvailable: true)
        #expect(ts == EngineChoice(engine: .ffmpeg, hwdec: .videotoolbox))
        #expect(DecoderPolicy.choose(container: "mkv", videoCodec: nil, settings: s, ffmpegAvailable: true).engine == .ffmpeg)
    }

    @Test(arguments: ["mpeg2video", "vp9", "av1"])
    func autoUsesSoftwareForCodecsWithoutHardware(codec: String) {
        let c = DecoderPolicy.choose(container: "mkv", videoCodec: codec, settings: s, ffmpegAvailable: true)
        #expect(c == EngineChoice(engine: .ffmpeg, hwdec: .none))
        // Even in an MP4, a software-only codec must not go to AVPlayer.
        #expect(DecoderPolicy.choose(container: "mp4", videoCodec: codec, settings: s, ffmpegAvailable: true).engine == .ffmpeg)
    }

    @Test func offSendsEverythingToFFmpegSoftware() {
        var settings = s
        settings.hardwareDecoding = .off
        #expect(DecoderPolicy.choose(container: "m3u8", videoCodec: "h264", settings: settings, ffmpegAvailable: true)
                == EngineChoice(engine: .ffmpeg, hwdec: .none))
    }

    @Test func onForcesHardwareEvenForMPEG2() {
        var settings = s
        settings.hardwareDecoding = .on
        #expect(DecoderPolicy.choose(container: "ts", videoCodec: "mpeg2video", settings: settings, ffmpegAvailable: true).hwdec == .videotoolbox)
    }

    @Test func copyBackMode() {
        var settings = s
        settings.hardwareMode = .copyBack
        #expect(DecoderPolicy.choose(container: "ts", videoCodec: "h264", settings: settings, ffmpegAvailable: true).hwdec == .videotoolboxCopy)
    }

    @Test func perChannelOverrideAndSessionFallback() {
        #expect(DecoderPolicy.choose(container: "m3u8", videoCodec: nil, settings: s, override: .software, ffmpegAvailable: true).hwdec == .none)
        var off = s
        off.hardwareDecoding = .off
        #expect(DecoderPolicy.choose(container: "ts", videoCodec: nil, settings: off, override: .hardware, ffmpegAvailable: true).hwdec == .videotoolbox)
        #expect(DecoderPolicy.choose(container: "ts", videoCodec: nil, settings: s, session: .software, ffmpegAvailable: true).hwdec == .none)
        // A switch back to hardware beats a per-channel Software override (that's what failed).
        #expect(DecoderPolicy.choose(container: "ts", videoCodec: nil, settings: s, override: .software, session: .hardware, ffmpegAvailable: true).hwdec == .videotoolbox)
        #expect(DecoderPolicy.choose(container: "m3u8", videoCodec: nil, settings: off, session: .hardware, ffmpegAvailable: true).engine == .avPlayer)
    }

    @Test func enginePreference() {
        var apple = s
        apple.enginePreference = .apple
        #expect(DecoderPolicy.choose(container: "ts", videoCodec: nil, settings: apple, ffmpegAvailable: true).engine == .avPlayer)
        var ff = s
        ff.enginePreference = .ffmpeg
        #expect(DecoderPolicy.choose(container: "m3u8", videoCodec: nil, settings: ff, ffmpegAvailable: true).engine == .ffmpeg)
    }

    @Test func withoutFFmpegEverythingUsesAVPlayer() {
        var off = s
        off.hardwareDecoding = .off
        let c = DecoderPolicy.choose(container: "ts", videoCodec: nil, settings: off, ffmpegAvailable: false)
        #expect(c.engine == .avPlayer)
        #expect(c.softwareUnavailable)
    }

    @Test func mpvOptions() {
        var settings = s
        settings.liveBufferSeconds = 5
        settings.deinterlacing = .on
        settings.audioOutput = .passthrough
        let o = Dictionary(DecoderPolicy.mpvOptions(for: EngineChoice(engine: .ffmpeg, hwdec: .videotoolboxCopy), settings: settings,
                                                    isLive: true, userAgent: "TSE-S-IPTV/1.0", cacheDirectory: "/tmp/x"),
                           uniquingKeysWith: { a, _ in a })
        #expect(o["hwdec"] == "videotoolbox-copy")
        #expect(o["cache-secs"] == "5")
        #expect(o["vf"] == "bwdif")
        #expect(o["audio-spdif"] == "ac3,eac3,truehd")
        #expect(o["user-agent"] == "TSE-S-IPTV/1.0")
        #expect(o["cache-on-disk"] == "yes")
    }
}

@Suite("Decoder switcher")
struct DecoderSwitcherTests {
    @Test func switchesEachWayOnceThenGivesUp() {
        var d = DecoderSwitcher()
        d.loaded(.hardware, at: 0)
        #expect(d.next(after: .hardware, softwareAvailable: true) == .software)
        d.loaded(.software, at: 1)
        #expect(d.next(after: .software, softwareAvailable: true) == nil, "hardware already tried")

        var fromSoftware = DecoderSwitcher()
        fromSoftware.loaded(.software, at: 0)
        #expect(fromSoftware.next(after: .software, softwareAvailable: true) == .hardware)

        d.reset()
        d.loaded(.software, at: 2)
        #expect(d.next(after: .software, softwareAvailable: true) == .hardware, "a new item starts afresh")
    }

    @Test func nothingToSwitchToWithoutFFmpeg() {
        var d = DecoderSwitcher()
        d.loaded(.hardware, at: 0)
        #expect(d.next(after: .hardware, softwareAvailable: false) == nil)
    }

    @Test func stallsWhenNothingPlays() {
        var d = DecoderSwitcher(startTimeout: 15)
        d.loaded(.hardware, at: 0)
        var stalled = false
        for t in 0...14 { stalled = d.check(position: 0, at: Double(t)) || stalled }
        #expect(!stalled)
        let atTimeout = d.check(position: 0, at: 15)
        #expect(atTimeout)
    }

    @Test func steadyProgressCountsAsStarted() {
        var d = DecoderSwitcher(startTimeout: 15)
        d.loaded(.software, at: 0)
        for t in 0...30 {
            let stalled = d.check(position: Double(t), at: Double(t))
            #expect(!stalled)
        }
        #expect(d.started)
    }

    @Test func jumpToResumePointDoesNotCount() {
        var d = DecoderSwitcher(startTimeout: 5)
        d.loaded(.hardware, at: 0)
        _ = d.check(position: 0, at: 0)
        _ = d.check(position: 1234, at: 1)   // seek to the resume point
        for t in 2...4 { _ = d.check(position: 1234, at: Double(t)) }
        #expect(!d.started)
        let atTimeout = d.check(position: 1234, at: 5)
        #expect(atTimeout)
    }
}

@Suite("Fallback monitor")
struct FallbackMonitorTests {
    @Test func triggersAboveThirtyPercentOverFiveSeconds() {
        var m = FallbackMonitor()
        var triggered = false
        for t in 0...6 {
            triggered = m.add(.init(time: Double(t), totalFrames: t * 25, droppedFrames: t * 10)) || triggered
        }
        #expect(triggered, "40% dropped")
    }

    @Test func ignoresHealthyPlaybackAndShortBursts() {
        var m = FallbackMonitor()
        var triggered = false
        for t in 0...10 {
            triggered = m.add(.init(time: Double(t), totalFrames: t * 25, droppedFrames: t)) || triggered
        }
        #expect(!triggered, "4% dropped")

        var burst = FallbackMonitor()
        let first = burst.add(.init(time: 0, totalFrames: 0, droppedFrames: 0))
        let second = burst.add(.init(time: 1, totalFrames: 25, droppedFrames: 20))
        #expect(!first && !second, "not enough history yet")
    }

    @Test func overridesPersistPerChannel() {
        let defaults = UserDefaults(suiteName: "test.overrides.\(UUID())")!
        let o = ChannelDecoderOverrides(defaults: defaults)
        #expect(o.override(for: 42) == .default)
        o.set(.software, for: 42)
        #expect(o.override(for: 42) == .software)
        o.set(.default, for: 42)
        #expect(o.override(for: 42) == .default)
    }

    @Test func settingsRoundTrip() {
        let defaults = UserDefaults(suiteName: "test.settings.\(UUID())")!
        var s = PlayerSettings()
        #expect(s.hardwareDecoding == .auto && s.liveBufferSeconds == 3 && s.matchFrameRateAndRange)
        s.hardwareDecoding = .off
        s.showStatsOverlay = true
        s.save(to: defaults)
        #expect(PlayerSettings.load(from: defaults) == s)
    }
}
