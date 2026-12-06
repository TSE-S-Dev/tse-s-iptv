// Runs wherever FFmpeg's libavformat is linked: macOS `swift test` and the tvOS simulator.
#if canImport(Libavformat)
import AVFoundation
import MediaRemux
import Foundation
import Testing

@Suite("MP4 remux")
struct FFRemuxerTests {
    @Test func tsRecordingWithClockRestartBecomesPlayableMP4() async throws {
        // Two 3 s H.264/AAC clips joined byte for byte: the clock restarts halfway, like a reconnect.
        let input = Bundle.module.url(forResource: "recording_reconnect.ts", withExtension: nil, subdirectory: "Fixtures/ts")!
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("remux-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: output) }

        try await FFRemuxer().remux(input, to: output)

        let asset = AVURLAsset(url: output)
        #expect(try await asset.load(.isPlayable))
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        let seconds = try await asset.load(.duration).seconds
        #expect(seconds > 5.5 && seconds < 6.6, "both halves kept, no gap or overlap: \(seconds)s")
    }

    @Test func notAVideoFails() async throws {
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("junk-\(UUID().uuidString).ts")
        let output = input.deletingPathExtension().appendingPathExtension("mp4")
        try Data(repeating: 0x42, count: 4096).write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        await #expect(throws: (any Error).self) { try await FFRemuxer().remux(input, to: output) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
}
#endif
