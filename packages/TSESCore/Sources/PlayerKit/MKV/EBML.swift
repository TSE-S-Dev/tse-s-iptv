import Foundation

/// EBML primitives (the binary format underneath Matroska).
enum EBML {
    /// Length of a variable-size integer from its first byte (1–8), or 0 if invalid.
    static func vintLength(_ first: UInt8) -> Int {
        first == 0 ? 0 : first.leadingZeroBitCount + 1
    }

    /// Value of a size vint (marker bit removed). `nil` when every value bit is 1 ("unknown size").
    static func vintValue(_ bytes: [UInt8]) -> Int64? {
        let length = bytes.count
        var value = UInt64(bytes[0] & (0xFF >> UInt8(length)))
        var allOnes = value == UInt64(0xFF >> UInt8(length))
        for b in bytes.dropFirst() {
            value = (value << 8) | UInt64(b)
            if b != 0xFF { allOnes = false }
        }
        return allOnes ? nil : Int64(value)
    }

    static func uint(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reduce(0) { ($0 << 8) | UInt64($1) }
    }

    static func int(_ bytes: ArraySlice<UInt8>) -> Int64 {
        guard let first = bytes.first else { return 0 }
        var v = Int64(Int8(bitPattern: first))
        for b in bytes.dropFirst() { v = (v << 8) | Int64(b) }
        return v
    }

    static func float(_ bytes: ArraySlice<UInt8>) -> Double {
        switch bytes.count {
        case 4: return Double(Float(bitPattern: UInt32(uint(bytes))))
        case 8: return Double(bitPattern: uint(bytes))
        default: return 0
        }
    }

    static func string(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// Walks the children of an in-memory master element.
struct EBMLElements: Sequence, IteratorProtocol {
    struct Element {
        let id: UInt32
        let body: ArraySlice<UInt8>
        var uint: UInt64 { EBML.uint(body) }
        var int: Int64 { EBML.int(body) }
        var float: Double { EBML.float(body) }
        var string: String { EBML.string(body) }
        var children: EBMLElements { EBMLElements(body) }
    }

    private let bytes: ArraySlice<UInt8>
    private var index: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        self.index = bytes.startIndex
    }

    init(_ bytes: [UInt8]) { self.init(bytes[...]) }

    mutating func next() -> Element? {
        guard index < bytes.endIndex else { return nil }
        let idLen = EBML.vintLength(bytes[index])
        guard idLen >= 1, idLen <= 4, index + idLen < bytes.endIndex else { return nil }
        let id = bytes[index ..< index + idLen].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        index += idLen
        let sizeLen = EBML.vintLength(bytes[index])
        guard sizeLen >= 1, sizeLen <= 8, index + sizeLen <= bytes.endIndex else { return nil }
        let size = EBML.vintValue(Array(bytes[index ..< index + sizeLen])) ?? Int64(bytes.endIndex - index - sizeLen)
        index += sizeLen
        let end = Swift.min(bytes.endIndex, index + Int(size))
        let body = bytes[index ..< end]
        index = end
        return Element(id: id, body: body)
    }
}

/// Matroska element IDs used by the remuxer.
enum MKVID {
    static let ebml: UInt32 = 0x1A45DFA3, docType: UInt32 = 0x4282
    static let segment: UInt32 = 0x18538067
    static let seekHead: UInt32 = 0x114D9B74, seek: UInt32 = 0x4DBB, seekID: UInt32 = 0x53AB, seekPosition: UInt32 = 0x53AC
    static let info: UInt32 = 0x1549A966, timecodeScale: UInt32 = 0x2AD7B1, duration: UInt32 = 0x4489
    static let tracks: UInt32 = 0x1654AE6B, trackEntry: UInt32 = 0xAE
    static let trackNumber: UInt32 = 0xD7, trackType: UInt32 = 0x83, codecID: UInt32 = 0x86, codecPrivate: UInt32 = 0x63A2
    static let defaultDuration: UInt32 = 0x23E383, language: UInt32 = 0x22B59C, languageBCP47: UInt32 = 0x22B59D
    static let name: UInt32 = 0x536E, flagDefault: UInt32 = 0x88
    static let video: UInt32 = 0xE0, pixelWidth: UInt32 = 0xB0, pixelHeight: UInt32 = 0xBA
    static let displayWidth: UInt32 = 0x54B0, displayHeight: UInt32 = 0x54BA
    static let colour: UInt32 = 0x55B0, matrixCoefficients: UInt32 = 0x55B1, range: UInt32 = 0x55B9
    static let transferCharacteristics: UInt32 = 0x55BA, primaries: UInt32 = 0x55BB
    static let audio: UInt32 = 0xE1, samplingFrequency: UInt32 = 0xB5, channels: UInt32 = 0x9F
    static let contentEncodings: UInt32 = 0x6D80, contentEncoding: UInt32 = 0x6240, contentEncodingType: UInt32 = 0x5033
    static let contentCompression: UInt32 = 0x5034, contentCompAlgo: UInt32 = 0x4254, contentCompSettings: UInt32 = 0x4255
    static let cues: UInt32 = 0x1C53BB6B, cuePoint: UInt32 = 0xBB, cueTime: UInt32 = 0xB3, cueTrackPositions: UInt32 = 0xB7
    static let cueTrack: UInt32 = 0xF7, cueClusterPosition: UInt32 = 0xF1
    static let cluster: UInt32 = 0x1F43B675, timecode: UInt32 = 0xE7
    static let simpleBlock: UInt32 = 0xA3, blockGroup: UInt32 = 0xA0, block: UInt32 = 0xA1, referenceBlock: UInt32 = 0xFB
    static let tags: UInt32 = 0x1254C367, attachments: UInt32 = 0x1941A469, chapters: UInt32 = 0x1043A770

    /// Level-1 elements: meeting one of these ends an unknown-size cluster.
    static let topLevel: Set<UInt32> = [seekHead, info, tracks, cues, cluster, tags, attachments, chapters]
}
