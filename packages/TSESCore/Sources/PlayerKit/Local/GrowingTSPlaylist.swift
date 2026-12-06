import Foundation

/// Plays an MPEG-TS recording while it is still being written, as live HLS on 127.0.0.1.
///
/// This is how one provider connection can both record and play a channel: the recorder writes the
/// stream to disk and the player follows the file, a few seconds behind. Because the whole recording
/// stays in the playlist (EVENT type), the viewer can also pause and rewind.
///
/// Segments are cut without re-encoding: each starts at a PAT (so it carries PAT and PMT, as HLS
/// requires), preferably the one just before a keyframe, and is timed with the stream's PCR clock.
actor GrowingTSPlaylist: LocalHLSSource {
    struct Segment: Equatable {
        var offset: Int64
        var length: Int64
        var duration: Double
        var discontinuity: Bool
    }

    static let packetSize = 188
    /// Aim for segments this long; never let one pass `maxSegment` (TARGETDURATION is fixed for live HLS).
    let target: Double
    let maxSegment: Double
    var targetDurationTag: Int { Int(maxSegment.rounded(.up)) + 1 }

    let fileURL: URL
    private let isComplete: @Sendable () async -> Bool
    private(set) var segments: [Segment] = []
    private(set) var finished = false

    // Scan state.
    private var scanned: Int64 = 0
    private var synced = false
    private var segStart: Int64 = 0
    private var segElapsed = 0.0
    private var lastPCR: Double?
    private var lastPAT: (offset: Int64, elapsed: Double)?
    /// The segment being collected follows a jump in the stream (tagged EXT-X-DISCONTINUITY).
    private var currentDiscontinuous = false
    /// A jump happened inside the current segment: cut at the next PAT and tag the segment after it.
    private var nextDiscontinuous = false
    private var forceCut = false
    private var pmtPID: Int?
    private var videoPID: Int?
    private var pcrPID: Int?

    init(fileURL: URL, target: Double = 2, maxSegment: Double = 3.5, isComplete: @escaping @Sendable () async -> Bool) {
        self.fileURL = fileURL
        self.target = target
        self.maxSegment = maxSegment
        self.isComplete = isComplete
    }

    // MARK: Serving

    func file(named name: String) async throws -> (bytes: [UInt8], type: String)? {
        if name == "index.m3u8" {
            await refresh()
            return (Array(playlist().utf8), "application/vnd.apple.mpegurl")
        }
        guard name.hasPrefix("seg"), name.hasSuffix(".ts"), let i = Int(name.dropFirst(3).dropLast(3)),
              segments.indices.contains(i) else { return nil }
        let s = segments[i]
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(s.offset))
        let data = try handle.read(upToCount: Int(s.length)) ?? Data()
        return ([UInt8](data), "video/mp2t")
    }

    func playlist() -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:\(targetDurationTag)", "#EXT-X-MEDIA-SEQUENCE:0",
                     "#EXT-X-PLAYLIST-TYPE:EVENT"]
        // Join a few seconds behind the newest data, like a live channel.
        if !finished { lines.append("#EXT-X-START:TIME-OFFSET=-\(Int(target * 3)),PRECISE=NO") }
        for (i, s) in segments.enumerated() {
            if s.discontinuity { lines.append("#EXT-X-DISCONTINUITY") }
            lines.append(String(format: "#EXTINF:%.3f,", s.duration))
            lines.append("seg\(i).ts")
        }
        if finished { lines.append("#EXT-X-ENDLIST") }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Scanning

    /// Reads whatever the recorder has written since the last call and cuts new segments.
    func refresh() async {
        guard !finished else { return }
        let complete = await isComplete()
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return }
        defer { try? handle.close() }
        let size = Int64((try? handle.seekToEnd()) ?? 0)
        while scanned + Int64(Self.packetSize) <= size {
            let count = Int(min(size - scanned, 4 << 20))
            try? handle.seek(toOffset: UInt64(scanned))
            guard let data = try? handle.read(upToCount: count), !data.isEmpty else { break }
            let bytes = [UInt8](data)
            let used = scan(bytes, base: scanned)
            if used == 0 { break }
            scanned += Int64(used)
        }
        if complete {
            // The recording has stopped: whatever is left is the last segment.
            if size > segStart {
                segments.append(Segment(offset: segStart, length: size - segStart, duration: max(segElapsed, 0.1),
                                        discontinuity: currentDiscontinuous))
            }
            finished = true
        }
    }

    /// Scans whole packets in `bytes` (which start at file offset `base`); returns how many bytes it consumed.
    private func scan(_ bytes: [UInt8], base: Int64) -> Int {
        let n = Self.packetSize
        var i = 0
        while i + n <= bytes.count {
            guard bytes[i] == 0x47 else {
                // Lost sync (the recorder reconnected mid-packet, or the file starts mid-packet): find it again.
                if let next = findSync(bytes, from: i + 1) {
                    if synced { markJump() }
                    i = next
                    continue
                }
                return max(i, bytes.count - 3 * n)  // keep the tail; it may hold the next sync
            }
            synced = true
            packet(bytes, at: i, offset: base + Int64(i))
            i += n
        }
        return i
    }

    private func findSync(_ b: [UInt8], from start: Int) -> Int? {
        let n = Self.packetSize
        var j = start
        while j + 2 * n < b.count {
            if b[j] == 0x47 && b[j + n] == 0x47 && b[j + 2 * n] == 0x47 { return j }
            j += 1
        }
        return nil
    }

    private func packet(_ b: [UInt8], at i: Int, offset: Int64) {
        let pusi = b[i + 1] & 0x40 != 0
        let pid = Int(b[i + 1] & 0x1F) << 8 | Int(b[i + 2])
        let afc = (b[i + 3] >> 4) & 0x3
        var payload = i + 4
        var randomAccess = false

        if afc & 0x2 != 0 {
            let afLength = Int(b[i + 4])
            payload = i + 5 + afLength
            if afLength > 0 {
                let flags = b[i + 5]
                randomAccess = flags & 0x40 != 0
                if flags & 0x10 != 0, afLength >= 7, pcrPID == nil || pid == pcrPID {
                    let base = Int64(b[i + 6]) << 25 | Int64(b[i + 7]) << 17 | Int64(b[i + 8]) << 9
                        | Int64(b[i + 9]) << 1 | Int64(b[i + 10] >> 7)
                    clock(Double(base) / 90_000)
                }
            }
        }

        if pid == 0 && pusi {
            parsePAT(b, payload: payload, end: i + Self.packetSize)
            if offset > segStart {
                lastPAT = (offset, segElapsed)
                // Cut here if a jump in the clock or a reconnect asked for it, or the segment is getting long.
                if forceCut || segElapsed >= maxSegment { cut(at: offset, elapsed: segElapsed) }
            }
        } else if pid == pmtPID && pusi {
            parsePMT(b, payload: payload, end: i + Self.packetSize)
        } else if pid == videoPID && pusi && randomAccess && segElapsed >= target, let pat = lastPAT {
            // A keyframe: cut at the PAT just before it, so the next segment starts with PAT, PMT and the keyframe.
            cut(at: pat.offset, elapsed: pat.elapsed)
        }
    }

    private func clock(_ pcr: Double) {
        if let last = lastPCR {
            var delta = pcr - last
            if delta < -1 && last > 95_000 && pcr < 1_000 { delta += Double(1 << 33) / 90_000 }  // 33-bit wrap
            if delta < 0 || delta > 5 {
                markJump()  // the stream's clock jumped: a reconnect or a provider splice
            } else {
                segElapsed += delta
            }
        }
        lastPCR = pcr
    }

    private func markJump() {
        nextDiscontinuous = true
        forceCut = true
        lastPCR = nil
    }

    private func cut(at offset: Int64, elapsed: Double) {
        guard offset > segStart else { return }
        segments.append(Segment(offset: segStart, length: offset - segStart, duration: max(elapsed, 0.1),
                                discontinuity: currentDiscontinuous))
        currentDiscontinuous = nextDiscontinuous
        nextDiscontinuous = false
        forceCut = false
        segElapsed -= elapsed
        segStart = offset
        lastPAT = nil
    }

    private func section(_ b: [UInt8], payload: Int, end: Int) -> ArraySlice<UInt8>? {
        guard payload < end else { return nil }
        let start = payload + 1 + Int(b[payload])  // pointer field
        guard start + 3 <= end else { return nil }
        let length = Int(b[start + 1] & 0x0F) << 8 | Int(b[start + 2])
        return b[start ..< min(end, start + 3 + length)]
    }

    private func parsePAT(_ b: [UInt8], payload: Int, end: Int) {
        guard let s = section(b, payload: payload, end: end), s.count >= 12 else { return }
        var j = s.startIndex + 8
        while j + 4 <= s.endIndex - 4 {
            let program = Int(s[j]) << 8 | Int(s[j + 1])
            let pid = Int(s[j + 2] & 0x1F) << 8 | Int(s[j + 3])
            if program != 0 { pmtPID = pid; return }
            j += 4
        }
    }

    private func parsePMT(_ b: [UInt8], payload: Int, end: Int) {
        guard let s = section(b, payload: payload, end: end), s.count >= 16 else { return }
        let base = s.startIndex
        pcrPID = Int(s[base + 8] & 0x1F) << 8 | Int(s[base + 9])
        let infoLength = Int(s[base + 10] & 0x0F) << 8 | Int(s[base + 11])
        var j = base + 12 + infoLength
        while j + 5 <= s.endIndex - 4 {
            let type = s[j]
            let pid = Int(s[j + 1] & 0x1F) << 8 | Int(s[j + 2])
            let esInfo = Int(s[j + 3] & 0x0F) << 8 | Int(s[j + 4])
            if [0x01, 0x02, 0x1B, 0x24, 0x42, 0xEA].contains(type) { videoPID = pid; break }
            j += 5 + esInfo
        }
    }
}

/// A recording being played while it is written. Keep it alive while playing; `close()` when done.
public final class GrowingRecordingSession: Sendable {
    public let playlistURL: URL
    private let id: String

    fileprivate init(playlistURL: URL, id: String) {
        self.playlistURL = playlistURL
        self.id = id
    }

    public func close() { LocalHLSServer.shared.unregister(id) }
}

public enum GrowingRecording {
    public enum Failure: LocalizedError {
        case noData
        public var errorDescription: String? { "The recording hasn't received any video yet." }
    }

    /// Serves `fileURL` as live HLS while it grows. Waits until `minimumSegments` are ready (or the
    /// recording has finished), so the player has something to start on.
    public static func open(fileURL: URL, minimumSegments: Int = 3, timeout: Duration = .seconds(30),
                            isComplete: @escaping @Sendable () async -> Bool) async throws -> GrowingRecordingSession {
        let source = GrowingTSPlaylist(fileURL: fileURL, isComplete: isComplete)
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while true {
            await source.refresh()
            let ready = await source.segments.count >= minimumSegments
            let finished = await source.finished
            if ready || finished {
                if finished, await source.segments.isEmpty { throw Failure.noData }
                break
            }
            if clock.now >= deadline {
                if await source.segments.isEmpty { throw Failure.noData }
                break
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        let port = try await LocalHLSServer.shared.start()
        let id = LocalHLSServer.shared.register(source)
        return GrowingRecordingSession(playlistURL: URL(string: "http://127.0.0.1:\(port)/\(id)/index.m3u8")!, id: id)
    }
}
