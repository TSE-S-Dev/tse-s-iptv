import Foundation

/// What Apple's player can decode from a Matroska track, and the MP4 sample entry that describes it.
enum VideoCodec: Sendable {
    case h264, hevc

    init?(codecID: String) {
        switch codecID {
        case "V_MPEG4/ISO/AVC": self = .h264
        case "V_MPEGH/ISO/HEVC": self = .hevc
        default: return nil
        }
    }

    var sampleEntry: String { self == .h264 ? "avc1" : "hvc1" }
    var configBox: String { self == .h264 ? "avcC" : "hvcC" }
}

enum AudioCodec: Sendable, Equatable {
    case aac, ac3, eac3

    init?(codecID: String) {
        if codecID == "A_AAC" || codecID.hasPrefix("A_AAC/") { self = .aac }
        else if codecID == "A_AC3" || codecID == "A_AC3/BSID9" || codecID == "A_AC3/BSID10" { self = .ac3 }
        else if codecID == "A_EAC3" { self = .eac3 }
        else { return nil }
    }

    var displayName: String {
        switch self { case .aac: "AAC"; case .ac3: "Dolby Digital"; case .eac3: "Dolby Digital Plus" }
    }
}

/// Human-readable codec names for error messages.
func friendlyCodecName(_ codecID: String) -> String {
    switch codecID {
    case "V_VP9": "VP9"
    case "V_VP8": "VP8"
    case "V_AV1": "AV1"
    case "V_MPEG2": "MPEG-2"
    case "V_MPEG4/ISO/ASP", "V_MPEG4/ISO/SP": "MPEG-4 Part 2 (DivX/Xvid)"
    case "V_MS/VFW/FOURCC": "a Video for Windows codec"
    case "A_DTS", "A_DTS/EXPRESS", "A_DTS/LOSSLESS": "DTS"
    case "A_TRUEHD": "Dolby TrueHD"
    case "A_FLAC": "FLAC"
    case "A_OPUS": "Opus"
    case "A_VORBIS": "Vorbis"
    case "A_MPEG/L3": "MP3"
    case "A_MPEG/L2": "MPEG audio"
    case "A_PCM/INT/LIT", "A_PCM/INT/BIG": "PCM"
    default: codecID
    }
}

// MARK: AAC

enum AACConfig {
    static let sampleRates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// AudioSpecificConfig: from CodecPrivate, or built from the legacy codec ID (A_AAC/MPEG4/LC…).
    static func audioSpecificConfig(for track: MatroskaFile.Track) -> [UInt8] {
        if !track.codecPrivate.isEmpty { return track.codecPrivate }
        let objectType: UInt16 = track.codecID.hasSuffix("/MAIN") ? 1 : track.codecID.hasSuffix("/SSR") ? 3 : track.codecID.hasSuffix("/LTP") ? 4 : 2
        let freqIndex = UInt16(sampleRates.firstIndex(of: track.sampleRate) ?? 3)
        let channels = UInt16(min(max(track.channels, 1), 7))
        let v = objectType << 11 | freqIndex << 7 | channels << 3
        return [UInt8(v >> 8), UInt8(v & 0xFF)]
    }

    static func samplesPerFrame(_ asc: [UInt8]) -> Int {
        // frameLengthFlag (GASpecificConfig) selects 960-sample frames; it sits right after the channel configuration.
        guard asc.count >= 2 else { return 1024 }
        return (asc[1] & 0x04) != 0 ? 960 : 1024
    }
}

// MARK: AC-3 / E-AC-3

private struct BitReader {
    let bytes: ArraySlice<UInt8>
    var bit = 0
    init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }
    mutating func read(_ n: Int) -> Int {
        var v = 0
        for _ in 0 ..< n {
            let index = bytes.startIndex + bit / 8
            let b = index < bytes.endIndex ? Int(bytes[index]) : 0
            v = (v << 1) | ((b >> (7 - bit % 8)) & 1)
            bit += 1
        }
        return v
    }
}

enum DolbyConfig {
    /// AC-3 frame sizes in 16-bit words, by frmsizecod, for 48, 44.1 and 32 kHz.
    private static let ac3FrameWords: [[Int]] = [
        [64, 64, 80, 80, 96, 96, 112, 112, 128, 128, 160, 160, 192, 192, 224, 224, 256, 256, 320, 320, 384, 384, 448, 448, 512, 512, 640, 640, 768, 768, 896, 896, 1024, 1024, 1152, 1152, 1280, 1280],
        [69, 70, 87, 88, 104, 105, 121, 122, 139, 140, 174, 175, 208, 209, 243, 244, 278, 279, 348, 349, 417, 418, 487, 488, 557, 558, 696, 697, 835, 836, 975, 976, 1114, 1115, 1253, 1254, 1393, 1394],
        [96, 96, 120, 120, 144, 144, 168, 168, 192, 192, 240, 240, 288, 288, 336, 336, 384, 384, 480, 480, 576, 576, 672, 672, 768, 768, 960, 960, 1152, 1152, 1344, 1344, 1536, 1536, 1728, 1728, 1920, 1920],
    ]
    private static let ac3Bitrates = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640]
    private static let channelsForAcmod = [2, 1, 2, 3, 3, 4, 4, 5]

    /// `dac3` box body from the first AC-3 syncframe.
    static func dac3(_ frame: ArraySlice<UInt8>) -> [UInt8]? {
        guard frame.count >= 8, frame[frame.startIndex] == 0x0B, frame[frame.startIndex + 1] == 0x77 else { return nil }
        var r = BitReader(frame.dropFirst(4))
        let fscod = r.read(2), frmsizecod = r.read(6)
        let bsid = r.read(5), bsmod = r.read(3), acmod = r.read(3)
        if acmod & 1 != 0 && acmod != 1 { _ = r.read(2) }
        if acmod & 4 != 0 { _ = r.read(2) }
        if acmod == 2 { _ = r.read(2) }
        let lfeon = r.read(1)
        let bitRateCode = frmsizecod >> 1
        let v = fscod << 22 | bsid << 17 | bsmod << 14 | acmod << 11 | lfeon << 10 | bitRateCode << 5
        return [UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    static func ac3Channels(_ frame: ArraySlice<UInt8>) -> Int {
        guard frame.count >= 8 else { return 2 }
        var r = BitReader(frame.dropFirst(4))
        _ = r.read(8); _ = r.read(8)
        let acmod = r.read(3)
        return channelsForAcmod[acmod]
    }

    /// Samples in a Matroska AC-3 block (one or more 1536-sample syncframes).
    static func ac3Samples(_ block: ArraySlice<UInt8>) -> Int {
        guard block.count >= 5 else { return 1536 }
        let fscod = Int(block[block.startIndex + 4] >> 6), frmsizecod = Int(block[block.startIndex + 4] & 0x3F)
        guard fscod < 3, frmsizecod < 38 else { return 1536 }
        let frameBytes = ac3FrameWords[fscod][frmsizecod] * 2
        return max(1, block.count / max(frameBytes, 1)) * 1536
    }

    struct EAC3Frame {
        var strmtyp = 0, substreamID = 0, frameBytes = 0, fscod = 0, numBlocks = 6, acmod = 0, lfeon = 0, bsid = 16
        var chanmap: Int?
        var sampleRate: Int { [48000, 44100, 32000, 24000][min(fscod, 3)] }
    }

    static func parseEAC3(_ f: ArraySlice<UInt8>) -> EAC3Frame? {
        guard f.count >= 6, f[f.startIndex] == 0x0B, f[f.startIndex + 1] == 0x77 else { return nil }
        var r = BitReader(f.dropFirst(2))
        var h = EAC3Frame()
        h.strmtyp = r.read(2)
        h.substreamID = r.read(3)
        h.frameBytes = (r.read(11) + 1) * 2
        h.fscod = r.read(2)
        if h.fscod == 3 {
            h.fscod = 3 + r.read(2)  // fscod2: half sample rates
            h.numBlocks = 6
        } else {
            h.numBlocks = [1, 2, 3, 6][r.read(2)]
        }
        h.acmod = r.read(3)
        h.lfeon = r.read(1)
        h.bsid = r.read(5)
        _ = r.read(5)  // dialnorm
        if r.read(1) == 1 { _ = r.read(8) }  // compr
        if h.acmod == 0 {
            _ = r.read(5)
            if r.read(1) == 1 { _ = r.read(8) }
        }
        if h.strmtyp == 1, r.read(1) == 1 { h.chanmap = r.read(16) }
        if h.fscod > 3 { h.fscod = 3 }  // stored as 3 in dec3 when fscod2 is used
        return h
    }

    /// Samples in a Matroska E-AC-3 block, counting independent substream 0 syncframes.
    static func eac3Samples(_ block: ArraySlice<UInt8>) -> Int {
        var i = block.startIndex, samples = 0
        while i < block.endIndex, let h = parseEAC3(block[i...]), h.frameBytes > 0 {
            if h.strmtyp != 1 && h.substreamID == 0 { samples += h.numBlocks * 256 }
            i += h.frameBytes
        }
        return samples > 0 ? samples : 1536
    }

    /// `dec3` box body (ETSI TS 102 366 Annex F) from the first E-AC-3 access unit.
    static func dec3(_ block: ArraySlice<UInt8>) -> (body: [UInt8], sampleRate: Int, channels: Int)? {
        var frames: [EAC3Frame] = []
        var i = block.startIndex
        while i < block.endIndex, let h = parseEAC3(block[i...]), h.frameBytes > 0 {
            frames.append(h)
            i += h.frameBytes
        }
        guard let main = frames.first(where: { $0.strmtyp != 1 }) else { return nil }
        let dependents = frames.filter { $0.strmtyp == 1 }
        var chanLoc = 0
        for d in dependents { if let m = d.chanmap { chanLoc |= (m >> 5) & 0x1FF } }
        let samplesPerFrame = main.numBlocks * 256
        let totalBytes = frames.reduce(0) { $0 + $1.frameBytes }
        let dataRate = totalBytes * 8 * main.sampleRate / max(samplesPerFrame, 1) / 1000

        var bits: [(Int, Int)] = [(dataRate, 13), (0, 3)]  // one independent substream
        bits += [(main.fscod, 2), (main.bsid, 5), (0, 1), (0, 1), (0, 3), (main.acmod, 3), (main.lfeon, 1), (0, 3)]
        bits.append((dependents.count, 4))
        bits.append(dependents.isEmpty ? (0, 1) : (chanLoc, 9))
        var out: [UInt8] = [], acc = 0, n = 0
        for (v, w) in bits {
            for k in stride(from: w - 1, through: 0, by: -1) {
                acc = (acc << 1) | ((v >> k) & 1); n += 1
                if n == 8 { out.append(UInt8(acc)); acc = 0; n = 0 }
            }
        }
        if n > 0 { out.append(UInt8(acc << (8 - n))) }
        let channels = channelsForAcmod[main.acmod] + main.lfeon + (dependents.isEmpty ? 0 : 2)
        return (out, main.sampleRate, channels)
    }
}
