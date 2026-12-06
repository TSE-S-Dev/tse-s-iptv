import AVFoundation
import Foundation
@testable import PlayerKit
import Testing

private func tsFixture(_ name: String) -> URL {
    Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/ts")!
}

private func firstPID(of segment: GrowingTSPlaylist.Segment, in data: Data) -> Int {
    let i = Int(segment.offset)
    return Int(data[i + 1] & 0x1F) << 8 | Int(data[i + 2])
}

@Suite("Recording played while it's written")
struct GrowingRecordingTests {
    @Test func cutsAtPATsAndTimesSegmentsWithPCR() async throws {
        let url = tsFixture("live.ts")
        let data = try Data(contentsOf: url)
        let playlist = GrowingTSPlaylist(fileURL: url) { true }
        await playlist.refresh()
        let segments = await playlist.segments
        #expect(await playlist.finished)
        #expect(segments.count >= 7)
        let total = segments.reduce(0) { $0 + $1.duration }
        #expect(abs(total - 20) < 0.5, "segment durations add up to the stream's length: \(total)")
        #expect(segments.dropLast().allSatisfy { $0.duration <= 3.6 })
        #expect(segments.dropFirst().allSatisfy { firstPID(of: $0, in: data) == 0 }, "every cut starts with a PAT")
        #expect(segments.last.map { $0.offset + $0.length } == Int64(data.count), "nothing is lost")
        #expect(!segments.contains { $0.discontinuity })
        let text = await playlist.playlist()
        #expect(text.contains("#EXT-X-PLAYLIST-TYPE:EVENT"))
        #expect(text.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    @Test func growingFileListsOnlyFinishedSegments() async throws {
        let source = try Data(contentsOf: tsFixture("live.ts"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("rec.ts")
        try source.prefix(source.count / 2).write(to: file)

        let playlist = GrowingTSPlaylist(fileURL: file) { false }
        await playlist.refresh()
        let half = await playlist.segments
        #expect(!half.isEmpty)
        #expect(!(await playlist.playlist()).contains("ENDLIST"))
        #expect(await playlist.playlist().contains("#EXT-X-START:TIME-OFFSET="))

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: source.suffix(from: source.count / 2))
        try handle.close()
        await playlist.refresh()
        let more = await playlist.segments
        #expect(more.count > half.count)
        #expect(Array(more.prefix(half.count)) == half, "earlier segments never change")
    }

    @Test func reconnectSpliceIsMarkedAsDiscontinuity() async throws {
        let playlist = GrowingTSPlaylist(fileURL: tsFixture("spliced.ts")) { true }
        await playlist.refresh()
        let segments = await playlist.segments
        #expect(segments.contains { $0.discontinuity })
        let total = segments.reduce(0) { $0 + $1.duration }
        #expect(total > 13 && total < 16, "about 9 s + 6 s; the 5000 s jump in the clock isn't counted: \(total)")
        #expect(await playlist.playlist().contains("#EXT-X-DISCONTINUITY"))
    }
}

/// The player follows a recording that's still being written, as it would when one connection is shared.
@Suite("Watching a recording as it's written", .serialized)
@MainActor
struct GrowingRecordingPlaybackTests {
    @Test func avPlayerFollowsTheRecording() async throws {
        let source = try Data(contentsOf: tsFixture("live.ts"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("rec.ts")
        FileManager.default.createFile(atPath: file.path, contents: nil)

        // A "recorder" writing 20 s of stream at 4× real time.
        final class Flag: @unchecked Sendable { var done = false }
        let flag = Flag()
        let writer = Task.detached {
            let handle = try FileHandle(forWritingTo: file)
            let chunk = source.count / 80
            var i = 0
            while i < source.count {
                try handle.write(contentsOf: source[i ..< min(i + chunk, source.count)])
                i += chunk
                try await Task.sleep(for: .milliseconds(62))
            }
            try handle.close()
            flag.done = true
        }

        let session = try await GrowingRecording.open(fileURL: file) { flag.done }
        defer { session.close() }
        let item = AVPlayerItem(url: session.playlistURL)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        var waited = 0.0
        while waited < 30, player.currentTime().seconds < 4, item.status != .failed {
            try await Task.sleep(for: .milliseconds(250))
            waited += 0.25
        }
        #expect(item.status == .readyToPlay, "\(item.error?.localizedDescription ?? "not ready")")
        #expect(player.currentTime().seconds >= 4, "didn't advance: \(player.currentTime().seconds)s")
        try await writer.value
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}
