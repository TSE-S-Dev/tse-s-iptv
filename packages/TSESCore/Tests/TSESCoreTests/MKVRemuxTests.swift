import AVFoundation
import Foundation
@testable import PlayerKit
import Testing

private func fixture(_ name: String) -> URL {
    Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/mkv")!
}

@Suite("MKV parsing")
struct MKVParsingTests {
    @Test func xiphEBMLAndFixedLacing() throws {
        // Track 1, time +10, flags with lacing bits; three frames of 2, 3 and 4 bytes.
        let payload: [UInt8] = [1, 1, 2, 2, 2, 3, 3, 3, 3]
        let xiph: [UInt8] = [0x81, 0x00, 0x0A, 0x82, 0x02, 2, 3] + payload
        let ebml: [UInt8] = [0x81, 0x00, 0x0A, 0x86, 0x02, 0x82, 0xC0] + payload  // 2, then +1 (0xC0 = 64-63)
        for block in [xiph, ebml] {
            let parsed = try #require(MatroskaFile.parseBlock(block[...]))
            #expect(parsed.track == 1)
            #expect(parsed.relativeTime == 10)
            #expect(parsed.frames.map(Array.init) == [[1, 1], [2, 2, 2], [3, 3, 3, 3]])
        }
        let fixed: [UInt8] = [0x81, 0x00, 0x00, 0x84, 0x02, 7, 7, 8, 8, 9, 9]
        let parsed = try #require(MatroskaFile.parseBlock(fixed[...]))
        #expect(parsed.frames.map(Array.init) == [[7, 7], [8, 8], [9, 9]])
    }

    @Test func readsTracksCuesAndSegments() async throws {
        let file = try await MatroskaFile.open(FileByteSource(url: fixture("h264_aac.mkv")))
        let video = try #require(file.tracks.first { $0.kind == .video })
        #expect(video.codecID == "V_MPEG4/ISO/AVC")
        #expect(video.width == 320 && video.height == 180)
        #expect(!video.codecPrivate.isEmpty)
        #expect(file.tracks.contains { $0.kind == .audio && $0.codecID == "A_AAC" })
        #expect(abs(Double(file.durationNs) / 1e9 - 6) < 0.2)
        #expect(!file.cues.isEmpty)
        let segments = file.segments(target: 2)
        #expect(segments.count >= 2)
        #expect(segments.first?.startNs == 0)
        #expect(segments.last?.endNs == file.durationNs)
    }

    @Test func refusesVP9WithAClearReason() async throws {
        let file = try await MatroskaFile.open(FileByteSource(url: fixture("vp9.mkv")))
        #expect(throws: MKVRemuxError.unsupportedVideo("VP9")) {
            try MKVRemuxer(file: file, source: FileByteSource(url: fixture("vp9.mkv")), audioTrack: nil)
        }
    }

    @Test(arguments: ["h264_aac.mkv", "h264_ac3.mkv", "hevc10_eac3.mkv"])
    func remuxesEverySegment(name: String) async throws {
        let source = FileByteSource(url: fixture(name))
        let remuxer = try MKVRemuxer(file: try await MatroskaFile.open(source), source: source, audioTrack: nil)
        let initSegment = try await remuxer.initSegment()
        #expect(Array(initSegment[4 ..< 8]) == Array("ftyp".utf8))
        let playlist = await remuxer.playlist()
        #expect(playlist.contains("#EXT-X-MAP:URI=\"init.mp4\""))
        #expect(playlist.hasSuffix("#EXT-X-ENDLIST\n"))
        let count = await remuxer.segments.count
        #expect(count >= 1)
        for i in 0 ..< count {
            let seg = try await remuxer.mediaSegment(i)
            #expect(Array(seg[4 ..< 8]) == Array("moof".utf8))
        }
    }
}

/// End to end: remux, serve on 127.0.0.1 and play with AVPlayer.
@Suite("MKV playback through AVPlayer", .serialized)
@MainActor
struct MKVPlaybackTests {
    @Test(arguments: ["h264_aac.mkv", "h264_ac3.mkv", "hevc10_eac3.mkv"])
    func playsWithAVPlayer(name: String) async throws {
        let session = try await MKVRemux.open(url: fixture(name))
        defer { session.close() }
        let asset = AVURLAsset(url: session.playlistURL)
        let tracksPlayable = try await asset.load(.isPlayable)
        #expect(tracksPlayable)

        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        var waited = 0.0
        while waited < 20, player.currentTime().seconds < 2, item.status != .failed {
            try await Task.sleep(for: .milliseconds(250))
            waited += 0.25
        }
        #expect(item.status == .readyToPlay, "\(name): \(item.error?.localizedDescription ?? "not ready")")
        #expect(player.currentTime().seconds >= 2, "\(name) didn't advance: \(player.currentTime().seconds)s")

        // Seek near the end and keep playing.
        await player.seek(to: CMTime(seconds: 4, preferredTimescale: 600))
        try await Task.sleep(for: .milliseconds(800))
        #expect(item.status == .readyToPlay)
        #expect(player.currentTime().seconds >= 4)
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

/// Developer check: set MKV_DUMP_DIR to write remuxed HLS to disk for inspection with ffprobe.
@Suite("MKV dump") struct MKVDump {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MKV_DUMP_DIR"] != nil),
          arguments: ["h264_aac.mkv", "h264_ac3.mkv", "hevc10_eac3.mkv"])
    func dump(name: String) async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MKV_DUMP_DIR"]!).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = FileByteSource(url: fixture(name))
        let remuxer = try MKVRemuxer(file: try await MatroskaFile.open(source), source: source, audioTrack: nil)
        try Data(try await remuxer.initSegment()).write(to: dir.appendingPathComponent("init.mp4"))
        try Data(await remuxer.playlist().utf8).write(to: dir.appendingPathComponent("index.m3u8"))
        for i in 0 ..< (await remuxer.segments.count) {
            try Data(try await remuxer.mediaSegment(i)).write(to: dir.appendingPathComponent("seg\(i).m4s"))
        }
    }
}
