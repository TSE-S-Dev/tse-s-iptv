import Foundation

public enum MKVRemuxError: LocalizedError, Equatable {
    case notMatroska
    case unknownSize
    case noCues
    case noVideo
    case unsupportedVideo(String)
    case unsupportedAudio(String)
    case encrypted
    case rangeNotSupported
    case truncated
    case corrupt(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .notMatroska: "This isn't a Matroska (MKV) file."
        case .unknownSize: "This MKV is a live stream, which can only be played with the FFmpeg engine."
        case .noCues: "This MKV has no seek index, so it can only be played with the FFmpeg engine."
        case .noVideo: "This MKV has no video track."
        case .unsupportedVideo(let c): "This film uses \(c) video, which Apple TV can't play without the FFmpeg engine."
        case .unsupportedAudio(let c): "This film's audio is \(c), which Apple TV can't play without the FFmpeg engine."
        case .encrypted: "This MKV is encrypted or compressed in a way that isn't supported."
        case .rangeNotSupported: "The provider doesn't allow seeking in this file, which MKV playback needs."
        case .truncated: "The file ended unexpectedly."
        case .corrupt(let m): "The MKV file is damaged (\(m))."
        case .network(let m): m
        }
    }
}

/// An audio track in an MKV, as offered to the user.
public struct MKVAudioTrack: Sendable, Equatable, Identifiable {
    public var id: Int  // Matroska track number
    public var title: String
    public var language: String?
    public var isSupported: Bool
}

/// Turns one MKV (H.264/HEVC with AAC/AC-3/E-AC-3) into fragmented-MP4 HLS, segment by segment, on demand.
/// No transcoding: frames are copied, so Apple TV decodes them in hardware.
actor MKVRemuxer {
    let file: MatroskaFile
    let source: ByteSource
    let video: MatroskaFile.Track
    let videoCodec: VideoCodec
    let audio: MatroskaFile.Track?
    let audioCodec: AudioCodec?
    let segments: [MatroskaFile.Segment]

    private let videoTimescale = 90_000
    private var audioSampleRate = 48_000
    private var audioConfig: [UInt8] = []
    private var audioChannels = 2
    private var audioSamplesPerFrame = 1024
    /// Constant shift added to presentation times so B-frame composition offsets are never negative.
    private let presentationShiftNs: Int64
    private var cachedInit: [UInt8]?

    init(file: MatroskaFile, source: ByteSource, audioTrack: Int?) throws {
        self.file = file
        self.source = source
        let videos = file.tracks.filter { $0.kind == .video }
        guard let v = videos.first else { throw MKVRemuxError.noVideo }
        guard let codec = VideoCodec(codecID: v.codecID), !v.codecPrivate.isEmpty else {
            throw MKVRemuxError.unsupportedVideo(friendlyCodecName(v.codecID))
        }
        guard !v.unsupportedEncoding else { throw MKVRemuxError.encrypted }
        video = v
        videoCodec = codec

        let audios = file.tracks.filter { $0.kind == .audio }
        let playable = audios.filter { AudioCodec(codecID: $0.codecID) != nil && !$0.unsupportedEncoding }
        if let wanted = audioTrack, let t = playable.first(where: { $0.number == wanted }) {
            audio = t
        } else {
            audio = playable.first(where: \.isDefault) ?? playable.first
        }
        if audio == nil, let first = audios.first { throw MKVRemuxError.unsupportedAudio(friendlyCodecName(first.codecID)) }
        audioCodec = audio.flatMap { AudioCodec(codecID: $0.codecID) }

        let frameNs = v.defaultDurationNs ?? 41_708_333
        presentationShiftNs = min(3 * frameNs, 500_000_000)
        segments = file.segments()
        if let audio { audioSampleRate = Int(audio.sampleRate.rounded()); audioChannels = audio.channels }
    }

    static func audioTracks(in file: MatroskaFile) -> [MKVAudioTrack] {
        file.tracks.filter { $0.kind == .audio }.map { t in
            let codec = AudioCodec(codecID: t.codecID)
            var title = t.name ?? Locale.current.localizedString(forLanguageCode: t.language ?? "") ?? "Track \(t.number)"
            title += " (\(codec?.displayName ?? friendlyCodecName(t.codecID)))"
            return MKVAudioTrack(id: t.number, title: title, language: t.language, isSupported: codec != nil && !t.unsupportedEncoding)
        }
    }

    // MARK: Playlist

    func playlist() -> String {
        let durations = segments.map { Double($0.endNs - $0.startNs) / 1e9 }
        let target = Int((durations.max() ?? 6).rounded(.up))
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(target)", "#EXT-X-MEDIA-SEQUENCE:0",
                     "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-INDEPENDENT-SEGMENTS", "#EXT-X-MAP:URI=\"init.mp4\""]
        for (i, d) in durations.enumerated() {
            lines.append(String(format: "#EXTINF:%.6f,", d))
            lines.append("seg\(i).m4s")
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Init segment

    func initSegment() async throws -> [UInt8] {
        if let cachedInit { return cachedInit }
        var tracks: [FMP4Track] = []
        let colour: (Int, Int, Int, Bool)? = video.colourPrimaries.map {
            ($0, video.transfer ?? 2, video.matrix ?? 2, video.fullRange ?? false)
        }
        var aspect: (Int, Int)?
        if video.displayWidth > 0, video.displayHeight > 0, video.width > 0, video.height > 0,
           video.displayWidth * video.height != video.displayHeight * video.width {
            aspect = (video.displayWidth * video.height, video.displayHeight * video.width)
        }
        tracks.append(FMP4Track(id: 1, timescale: videoTimescale,
                                media: .video(videoCodec, width: video.width, height: video.height,
                                              config: video.codecPrivate, colour: colour, pixelAspect: aspect)))
        if let audio, let codec = audioCodec {
            switch codec {
            case .aac:
                audioConfig = AACConfig.audioSpecificConfig(for: audio)
                audioSamplesPerFrame = AACConfig.samplesPerFrame(audioConfig)
            case .ac3, .eac3:
                // The Dolby boxes come from the first audio frame's headers.
                guard let first = try await firstAudioFrame() else { throw MKVRemuxError.corrupt("no audio frames") }
                if codec == .ac3 {
                    guard let body = DolbyConfig.dac3(first[...]) else { throw MKVRemuxError.corrupt("bad AC-3 header") }
                    audioConfig = body
                    audioChannels = DolbyConfig.ac3Channels(first[...])
                } else {
                    guard let d = DolbyConfig.dec3(first[...]) else { throw MKVRemuxError.corrupt("bad E-AC-3 header") }
                    audioConfig = d.body
                    audioSampleRate = d.sampleRate
                    audioChannels = d.channels
                }
            }
            tracks.append(FMP4Track(id: 2, timescale: audioSampleRate,
                                    media: .audio(codec, sampleRate: audioSampleRate, channels: audioChannels, config: audioConfig)))
        }
        let bytes = FMP4Writer.initSegment(tracks: tracks)
        cachedInit = bytes
        return bytes
    }

    private func firstAudioFrame() async throws -> [UInt8]? {
        guard let audio, let first = segments.first else { return nil }
        let frames = try await file.frames(for: first, isLast: segments.count == 1, video: video, audio: audio,
                                           audioFrameNs: 32_000_000, source: source)
        return frames.audio.first?.data
    }

    // MARK: Media segments

    func mediaSegment(_ index: Int) async throws -> [UInt8] {
        guard segments.indices.contains(index) else { throw MKVRemuxError.corrupt("no segment \(index)") }
        if cachedInit == nil { _ = try await initSegment() }
        let segment = segments[index]
        let audioFrameNs = Int64(audioSamplesPerFrame) * 1_000_000_000 / Int64(max(audioSampleRate, 1))
        let frames = try await file.frames(for: segment, isLast: index == segments.count - 1, video: video, audio: audio,
                                           audioFrameNs: audioFrameNs, source: source)
        guard !frames.video.isEmpty else { throw MKVRemuxError.corrupt("segment \(index) has no video") }

        // Video: decode times are the sorted presentation times (Matroska stores presentation times only).
        func ticks(_ ns: Int64) -> Int64 { (ns * Int64(videoTimescale) + 500_000_000) / 1_000_000_000 }
        let sorted = frames.video.map(\.ptsNs).sorted()
        let dts = sorted.map(ticks)
        let endDts = ticks(index == segments.count - 1 ? max(segment.endNs, sorted.last! + 1) : segment.endNs)
        let defaultTicks = ticks(video.defaultDurationNs ?? 40_000_000)
        var videoSamples: [FMP4Sample] = []
        for (i, f) in frames.video.enumerated() {
            let next = i + 1 < dts.count ? dts[i + 1] : endDts
            var duration = next - dts[i]
            if duration <= 0 { duration = defaultTicks }
            let cto = ticks(f.ptsNs + presentationShiftNs) - dts[i]
            videoSamples.append(FMP4Sample(data: f.data, duration: Int(duration), compositionOffset: Int(max(0, cto)), isSync: f.isKeyframe))
        }

        var tracks: [(id: Int, baseDecodeTime: Int64, samples: [FMP4Sample], isVideo: Bool)] = [
            (1, dts[0], videoSamples, true),
        ]
        if let codec = audioCodec, let first = frames.audio.first {
            let samples = frames.audio.map { f -> FMP4Sample in
                let n: Int
                switch codec {
                case .aac: n = audioSamplesPerFrame
                case .ac3: n = DolbyConfig.ac3Samples(f.data[...])
                case .eac3: n = DolbyConfig.eac3Samples(f.data[...])
                }
                return FMP4Sample(data: f.data, duration: n)
            }
            let base = ((first.ptsNs + presentationShiftNs) * Int64(audioSampleRate) + 500_000_000) / 1_000_000_000
            tracks.append((2, max(0, base), samples, false))
        }
        return FMP4Writer.mediaSegment(sequence: index + 1, tracks: tracks)
    }
}
