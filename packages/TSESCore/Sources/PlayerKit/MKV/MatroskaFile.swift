import Foundation

/// The parts of a Matroska file the remuxer needs: tracks, timing and the seek index (Cues).
struct MatroskaFile: Sendable {
    struct Track: Sendable {
        enum Kind: Sendable { case video, audio, subtitle, other }
        var number: Int = 0
        var kind: Kind = .other
        var codecID = ""
        var codecPrivate: [UInt8] = []
        var defaultDurationNs: Int64?
        var language: String?
        var name: String?
        var isDefault = true
        // Video
        var width = 0, height = 0, displayWidth = 0, displayHeight = 0
        var colourPrimaries: Int?, transfer: Int?, matrix: Int?, fullRange: Bool?
        // Audio
        var sampleRate: Double = 0
        var channels = 2
        /// Header stripping (ContentCompAlgo 3): these bytes are prepended to every frame.
        var strippedHeader: [UInt8] = []
        var unsupportedEncoding = false
    }

    struct CuePoint: Sendable {
        var timeNs: Int64
        /// Absolute file offset of the cluster holding this keyframe.
        var clusterOffset: Int64
    }

    /// One HLS segment: starts at a video keyframe.
    struct Segment: Sendable {
        var startNs: Int64
        var endNs: Int64
        var clusterOffset: Int64
    }

    var tracks: [Track] = []
    var timecodeScaleNs: Int64 = 1_000_000
    var durationNs: Int64 = 0
    var cues: [CuePoint] = []
    var segmentDataStart: Int64 = 0
    var segmentDataEnd: Int64 = 0
    /// Absolute offsets of level-1 elements after the clusters (Cues, Tags…), to know where clusters end.
    var trailingElementOffsets: [Int64] = []

    // MARK: Opening

    static func open(_ source: ByteSource) async throws -> MatroskaFile {
        var file = MatroskaFile()
        let cursor = StreamCursor(source: source, chunkSize: 128 * 1024)

        // EBML header.
        guard try await cursor.readID() == MKVID.ebml, let headerSize = try await cursor.readSize() else {
            throw MKVRemuxError.notMatroska
        }
        let header = try await cursor.readBytes(Int(headerSize))
        let docType = EBMLElements(header).first { $0.id == MKVID.docType }?.string ?? "matroska"
        guard docType == "matroska" || docType == "webm" else { throw MKVRemuxError.notMatroska }

        // Segment.
        guard try await cursor.readID() == MKVID.segment else { throw MKVRemuxError.notMatroska }
        guard let segmentSize = try await cursor.readSize() else { throw MKVRemuxError.unknownSize }
        file.segmentDataStart = cursor.position
        file.segmentDataEnd = cursor.position + segmentSize

        var seekPositions: [UInt32: Int64] = [:]
        var haveInfo = false, haveTracks = false, haveCues = false

        // Level-1 elements up to the first cluster.
        while cursor.position < file.segmentDataEnd {
            let elementStart = cursor.position
            guard let id = try await cursor.readID() else { break }
            guard let size = try await cursor.readSize() else { throw MKVRemuxError.unknownSize }
            switch id {
            case MKVID.seekHead:
                for seek in EBMLElements(try await cursor.readBytes(Int(size))) where seek.id == MKVID.seek {
                    var sid: UInt32?, pos: Int64?
                    for c in seek.children {
                        if c.id == MKVID.seekID { sid = UInt32(truncatingIfNeeded: c.uint) }
                        if c.id == MKVID.seekPosition { pos = Int64(c.uint) }
                    }
                    if let sid, let pos { seekPositions[sid] = file.segmentDataStart + pos }
                }
            case MKVID.info:
                file.parseInfo(try await cursor.readBytes(Int(size))); haveInfo = true
            case MKVID.tracks:
                file.parseTracks(try await cursor.readBytes(Int(size))); haveTracks = true
            case MKVID.cues:
                file.parseCues(try await cursor.readBytes(Int(size))); haveCues = true
            case MKVID.cluster:
                cursor.seek(to: elementStart)
            default:
                cursor.skip(size)
            }
            if id == MKVID.cluster { break }
        }
        let firstCluster = cursor.position

        // Anything not seen yet is found through the SeekHead (Cues usually sit after the clusters).
        func readElement(at offset: Int64) async throws -> [UInt8] {
            cursor.seek(to: offset)
            _ = try await cursor.readID()
            guard let size = try await cursor.readSize() else { throw MKVRemuxError.unknownSize }
            return try await cursor.readBytes(Int(size))
        }
        if !haveInfo, let pos = seekPositions[MKVID.info] { file.parseInfo(try await readElement(at: pos)); haveInfo = true }
        if !haveTracks, let pos = seekPositions[MKVID.tracks] { file.parseTracks(try await readElement(at: pos)); haveTracks = true }
        if !haveCues, let pos = seekPositions[MKVID.cues] {
            cursor.chunkSize = 512 * 1024
            file.parseCues(try await readElement(at: pos)); haveCues = true
        }
        file.trailingElementOffsets = seekPositions.values.filter { $0 > firstCluster }.sorted()

        guard haveTracks else { throw MKVRemuxError.corrupt("no track list") }
        guard haveCues, !file.cues.isEmpty else { throw MKVRemuxError.noCues }
        if file.durationNs <= 0 {
            // No duration in Info: assume the last keyframe is about one GOP from the end.
            file.durationNs = (file.cues.last?.timeNs ?? 0) + 5_000_000_000
        }
        return file
    }

    private mutating func parseInfo(_ bytes: [UInt8]) {
        var duration: Double?
        for e in EBMLElements(bytes) {
            if e.id == MKVID.timecodeScale { timecodeScaleNs = Int64(e.uint) }
            if e.id == MKVID.duration { duration = e.float }
        }
        if let duration { durationNs = Int64(duration * Double(timecodeScaleNs)) }
    }

    private mutating func parseTracks(_ bytes: [UInt8]) {
        for entry in EBMLElements(bytes) where entry.id == MKVID.trackEntry {
            var t = Track()
            var bcp47: String?
            for e in entry.children {
                switch e.id {
                case MKVID.trackNumber: t.number = Int(e.uint)
                case MKVID.trackType:
                    switch e.uint { case 1: t.kind = .video; case 2: t.kind = .audio; case 0x11: t.kind = .subtitle; default: t.kind = .other }
                case MKVID.codecID: t.codecID = e.string
                case MKVID.codecPrivate: t.codecPrivate = Array(e.body)
                case MKVID.defaultDuration: t.defaultDurationNs = Int64(e.uint)
                case MKVID.language: t.language = e.string
                case MKVID.languageBCP47: bcp47 = e.string
                case MKVID.name: t.name = e.string
                case MKVID.flagDefault: t.isDefault = e.uint != 0
                case MKVID.video:
                    for v in e.children {
                        switch v.id {
                        case MKVID.pixelWidth: t.width = Int(v.uint)
                        case MKVID.pixelHeight: t.height = Int(v.uint)
                        case MKVID.displayWidth: t.displayWidth = Int(v.uint)
                        case MKVID.displayHeight: t.displayHeight = Int(v.uint)
                        case MKVID.colour:
                            for c in v.children {
                                switch c.id {
                                case MKVID.primaries: t.colourPrimaries = Int(c.uint)
                                case MKVID.transferCharacteristics: t.transfer = Int(c.uint)
                                case MKVID.matrixCoefficients: t.matrix = Int(c.uint)
                                case MKVID.range: t.fullRange = c.uint == 2
                                default: break
                                }
                            }
                        default: break
                        }
                    }
                case MKVID.audio:
                    for a in e.children {
                        if a.id == MKVID.samplingFrequency { t.sampleRate = a.float }
                        if a.id == MKVID.channels { t.channels = Int(a.uint) }
                    }
                case MKVID.contentEncodings:
                    for enc in e.children where enc.id == MKVID.contentEncoding {
                        for c in enc.children {
                            if c.id == MKVID.contentEncodingType, c.uint != 0 { t.unsupportedEncoding = true }  // encrypted
                            if c.id == MKVID.contentCompression {
                                var algo: UInt64 = 0  // default is zlib
                                var settings: [UInt8] = []
                                for x in c.children {
                                    if x.id == MKVID.contentCompAlgo { algo = x.uint }
                                    if x.id == MKVID.contentCompSettings { settings = Array(x.body) }
                                }
                                if algo == 3 { t.strippedHeader = settings } else { t.unsupportedEncoding = true }
                            }
                        }
                    }
                default: break
                }
            }
            if t.language == nil || t.language == "und" { t.language = bcp47 ?? t.language }
            if t.sampleRate == 0 { t.sampleRate = 48000 }
            tracks.append(t)
        }
    }

    private mutating func parseCues(_ bytes: [UInt8]) {
        let videoNumber = tracks.first { $0.kind == .video }?.number
        var points: [CuePoint] = []
        for point in EBMLElements(bytes) where point.id == MKVID.cuePoint {
            var time: Int64?
            var position: Int64?
            var matchesVideo = false
            for e in point.children {
                if e.id == MKVID.cueTime { time = Int64(e.uint) }
                if e.id == MKVID.cueTrackPositions {
                    var track: Int?, pos: Int64?
                    for p in e.children {
                        if p.id == MKVID.cueTrack { track = Int(p.uint) }
                        if p.id == MKVID.cueClusterPosition { pos = Int64(p.uint) }
                    }
                    if position == nil || track == videoNumber { position = pos }
                    if track == videoNumber { matchesVideo = true }
                }
            }
            if let time, let position, videoNumber == nil || matchesVideo || tracks.isEmpty {
                points.append(CuePoint(timeNs: time * timecodeScaleNs, clusterOffset: segmentDataStart + position))
            }
        }
        cues = points.sorted { $0.timeNs < $1.timeNs }
    }

    // MARK: Segments

    /// Keyframe-aligned segments of at least `target` seconds.
    func segments(target: Double = 4) -> [Segment] {
        let targetNs = Int64(target * 1_000_000_000)
        var kept: [CuePoint] = []
        for cue in cues {
            if let last = kept.last, cue.timeNs - last.timeNs < targetNs || cue.clusterOffset == last.clusterOffset && cue.timeNs == last.timeNs { continue }
            kept.append(cue)
        }
        // Don't leave a tiny last segment.
        if kept.count > 1, durationNs - kept[kept.count - 1].timeNs < targetNs / 2 { kept.removeLast() }
        return kept.enumerated().map { i, cue in
            Segment(startNs: i == 0 ? min(cue.timeNs, 0) : cue.timeNs,
                    endNs: i + 1 < kept.count ? kept[i + 1].timeNs : max(durationNs, cue.timeNs + 1),
                    clusterOffset: cue.clusterOffset)
        }
    }

    /// Where the clusters end (the first level-1 element after them, or the end of the segment).
    func clusterAreaEnd(after offset: Int64) -> Int64 {
        trailingElementOffsets.first { $0 > offset } ?? segmentDataEnd
    }

    // MARK: Blocks

    struct Frame: Sendable {
        var ptsNs: Int64
        var data: [UInt8]
        var isKeyframe: Bool
    }

    /// Reads the frames of `video` (and `audio`) that belong to a segment: video from its first keyframe up to the
    /// next segment's keyframe (decode order), audio with timestamps in [start, end).
    func frames(for segment: Segment, isLast: Bool, video: Track, audio: Track?, audioFrameNs: Int64,
                source: ByteSource) async throws -> (video: [Frame], audio: [Frame]) {
        let cursor = StreamCursor(source: source, position: segment.clusterOffset, chunkSize: 1024 * 1024)
        let end = clusterAreaEnd(after: segment.clusterOffset)
        var videoFrames: [Frame] = [], audioFrames: [Frame] = []
        var started = false, videoDone = false, audioDone = audio == nil

        func handle(_ block: ArraySlice<UInt8>, clusterTime: Int64, keyframeHint: Bool?) throws {
            guard let parsed = Self.parseBlock(block) else { return }
            let pts = (clusterTime + Int64(parsed.relativeTime)) * timecodeScaleNs
            if parsed.track == video.number {
                let key = keyframeHint ?? parsed.keyframe
                if !started {
                    guard key, pts >= segment.startNs else { return }
                    started = true
                } else if key, !isLast, pts >= segment.endNs {
                    videoDone = true
                    return
                }
                if !videoDone {
                    for f in parsed.frames { videoFrames.append(Frame(ptsNs: pts, data: video.strippedHeader + f, isKeyframe: key)) }
                }
            } else if let audio, parsed.track == audio.number {
                for (j, f) in parsed.frames.enumerated() {
                    let t = pts + Int64(j) * audioFrameNs
                    if t >= segment.endNs && !isLast { audioDone = true; continue }
                    if t >= segment.startNs { audioFrames.append(Frame(ptsNs: t, data: audio.strippedHeader + f, isKeyframe: true)) }
                }
            }
        }

        clusters: while cursor.position < end, !(videoDone && audioDone) {
            guard let id = try await cursor.readID() else { break }
            let size = try await cursor.readSize()
            guard id == MKVID.cluster else { break }  // Cues, Tags…: the clusters are over
            let clusterEnd = size.map { cursor.position + $0 } ?? end
            var clusterTime: Int64 = 0
            while cursor.position < clusterEnd {
                let childStart = cursor.position
                guard let cid = try await cursor.readID() else { break clusters }
                if size == nil && MKVID.topLevel.contains(cid) { cursor.seek(to: childStart); break }  // unknown-size cluster ended
                guard let csize = try await cursor.readSize() else { throw MKVRemuxError.corrupt("unknown-size block") }
                switch cid {
                case MKVID.timecode:
                    clusterTime = Int64(EBML.uint(try await cursor.readBytes(Int(csize))[...]))
                case MKVID.simpleBlock:
                    try handle(try await cursor.readBytes(Int(csize))[...], clusterTime: clusterTime, keyframeHint: nil)
                case MKVID.blockGroup:
                    var block: ArraySlice<UInt8>?
                    var hasReference = false
                    let group = try await cursor.readBytes(Int(csize))
                    for e in EBMLElements(group) {
                        if e.id == MKVID.block { block = e.body }
                        if e.id == MKVID.referenceBlock { hasReference = true }
                    }
                    if let block { try handle(block, clusterTime: clusterTime, keyframeHint: !hasReference) }
                default:
                    cursor.skip(csize)
                }
                if videoDone && audioDone { break clusters }
            }
        }
        return (videoFrames, audioFrames)
    }

    struct ParsedBlock {
        var track: Int
        var relativeTime: Int16
        var keyframe: Bool
        var frames: [ArraySlice<UInt8>]
    }

    /// A (Simple)Block: track number, relative timestamp, flags, then one frame or several laced frames.
    static func parseBlock(_ b: ArraySlice<UInt8>) -> ParsedBlock? {
        var i = b.startIndex
        guard i < b.endIndex else { return nil }
        let tLen = EBML.vintLength(b[i])
        guard tLen >= 1, i + tLen + 3 <= b.endIndex else { return nil }
        let track = Int(EBML.vintValue(Array(b[i ..< i + tLen])) ?? 0)
        i += tLen
        let rel = Int16(bitPattern: UInt16(b[i]) << 8 | UInt16(b[i + 1]))
        let flags = b[i + 2]
        i += 3
        let keyframe = flags & 0x80 != 0
        let lacing = (flags >> 1) & 0x03
        if lacing == 0 { return ParsedBlock(track: track, relativeTime: rel, keyframe: keyframe, frames: [b[i...]]) }

        guard i < b.endIndex else { return nil }
        let count = Int(b[i]) + 1
        i += 1
        var sizes: [Int] = []
        switch lacing {
        case 1:  // Xiph
            for _ in 0 ..< count - 1 {
                var size = 0
                while i < b.endIndex { let v = Int(b[i]); i += 1; size += v; if v != 255 { break } }
                sizes.append(size)
            }
        case 3:  // EBML
            guard i < b.endIndex else { return nil }
            let l0 = EBML.vintLength(b[i])
            guard l0 >= 1, i + l0 <= b.endIndex else { return nil }
            var size = Int(EBML.vintValue(Array(b[i ..< i + l0])) ?? 0)
            i += l0
            sizes.append(size)
            for _ in 0 ..< max(0, count - 2) {
                guard i < b.endIndex else { return nil }
                let l = EBML.vintLength(b[i])
                guard l >= 1, i + l <= b.endIndex else { return nil }
                let raw = Int64(EBML.vintValue(Array(b[i ..< i + l])) ?? 0)
                let bias = (Int64(1) << (7 * l - 1)) - 1
                size += Int(raw - bias)
                i += l
                sizes.append(size)
            }
        case 2:  // fixed
            let each = (b.endIndex - i) / count
            sizes = Array(repeating: each, count: count - 1)
        default: return nil
        }
        var frames: [ArraySlice<UInt8>] = []
        for s in sizes {
            guard s >= 0, i + s <= b.endIndex else { return nil }
            frames.append(b[i ..< i + s])
            i += s
        }
        frames.append(b[i...])
        return ParsedBlock(track: track, relativeTime: rel, keyframe: keyframe, frames: frames)
    }
}
