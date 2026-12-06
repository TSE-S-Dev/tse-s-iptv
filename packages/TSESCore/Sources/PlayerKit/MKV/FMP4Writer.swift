import Foundation

/// Minimal ISO-BMFF writer for fragmented MP4 (CMAF-style) HLS: one init segment, then moof+mdat fragments.
struct ByteWriter {
    var bytes: [UInt8] = []
    mutating func u8(_ v: Int) { bytes.append(UInt8(truncatingIfNeeded: v)) }
    mutating func u16(_ v: Int) { u8(v >> 8); u8(v) }
    mutating func u24(_ v: Int) { u8(v >> 16); u8(v >> 8); u8(v) }
    mutating func u32(_ v: Int) { u8(v >> 24); u8(v >> 16); u8(v >> 8); u8(v) }
    mutating func u32(_ v: UInt32) { u32(Int(v)) }
    mutating func u64(_ v: Int64) { u32(Int(truncatingIfNeeded: v >> 32)); u32(Int(truncatingIfNeeded: v & 0xFFFF_FFFF)) }
    mutating func fourCC(_ s: String) { bytes.append(contentsOf: Array(s.utf8.prefix(4))) }
    mutating func zeros(_ n: Int) { bytes.append(contentsOf: repeatElement(0, count: n)) }
    mutating func append(_ b: [UInt8]) { bytes.append(contentsOf: b) }

    mutating func box(_ type: String, _ body: (inout ByteWriter) -> Void) {
        var inner = ByteWriter()
        body(&inner)
        u32(8 + inner.bytes.count)
        fourCC(type)
        append(inner.bytes)
    }

    mutating func fullBox(_ type: String, version: Int, flags: Int, _ body: (inout ByteWriter) -> Void) {
        box(type) { w in
            w.u8(version)
            w.u24(flags)
            body(&w)
        }
    }

    mutating func matrix() {
        for v in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] { u32(v) }
    }
}

struct FMP4Track {
    enum Media { case video(VideoCodec, width: Int, height: Int, config: [UInt8], colour: (Int, Int, Int, Bool)?, pixelAspect: (Int, Int)?)
                 case audio(AudioCodec, sampleRate: Int, channels: Int, config: [UInt8]) }
    var id: Int
    var timescale: Int
    var media: Media
}

struct FMP4Sample {
    var data: [UInt8]
    var duration: Int
    var compositionOffset: Int = 0
    var isSync: Bool = true
}

enum FMP4Writer {
    static func initSegment(tracks: [FMP4Track]) -> [UInt8] {
        var w = ByteWriter()
        w.box("ftyp") { b in b.fourCC("iso6"); b.u32(0); b.fourCC("iso6"); b.fourCC("cmfc"); b.fourCC("isom"); b.fourCC("mp41") }
        w.box("moov") { moov in
            moov.fullBox("mvhd", version: 0, flags: 0) { b in
                b.u32(0); b.u32(0); b.u32(1000); b.u32(0)
                b.u32(0x0001_0000); b.u16(0x0100); b.zeros(10); b.matrix(); b.zeros(24)
                b.u32((tracks.map(\.id).max() ?? 0) + 1)
            }
            for t in tracks { trak(&moov, t) }
            moov.box("mvex") { mvex in
                for t in tracks {
                    mvex.fullBox("trex", version: 0, flags: 0) { b in b.u32(t.id); b.u32(1); b.u32(0); b.u32(0); b.u32(0) }
                }
            }
        }
        return w.bytes
    }

    private static func trak(_ w: inout ByteWriter, _ t: FMP4Track) {
        var isVideo = false, width = 0, height = 0
        if case .video(_, let wd, let ht, _, _, _) = t.media { isVideo = true; width = wd; height = ht }
        w.box("trak") { trak in
            trak.fullBox("tkhd", version: 0, flags: 3) { b in
                b.u32(0); b.u32(0); b.u32(t.id); b.u32(0); b.u32(0); b.zeros(8)
                b.u16(0); b.u16(0); b.u16(isVideo ? 0 : 0x0100); b.u16(0)
                b.matrix(); b.u32(width << 16); b.u32(height << 16)
            }
            trak.box("mdia") { mdia in
                mdia.fullBox("mdhd", version: 0, flags: 0) { b in
                    b.u32(0); b.u32(0); b.u32(t.timescale); b.u32(0); b.u16(0x55C4); b.u16(0)  // language "und"
                }
                mdia.fullBox("hdlr", version: 0, flags: 0) { b in
                    b.u32(0); b.fourCC(isVideo ? "vide" : "soun"); b.zeros(12)
                    b.append(Array((isVideo ? "VideoHandler" : "SoundHandler").utf8)); b.u8(0)
                }
                mdia.box("minf") { minf in
                    if isVideo { minf.fullBox("vmhd", version: 0, flags: 1) { b in b.zeros(8) } }
                    else { minf.fullBox("smhd", version: 0, flags: 0) { b in b.zeros(4) } }
                    minf.box("dinf") { dinf in
                        dinf.fullBox("dref", version: 0, flags: 0) { b in
                            b.u32(1)
                            b.fullBox("url ", version: 0, flags: 1) { _ in }
                        }
                    }
                    minf.box("stbl") { stbl in
                        stbl.fullBox("stsd", version: 0, flags: 0) { b in b.u32(1); sampleEntry(&b, t) }
                        stbl.fullBox("stts", version: 0, flags: 0) { b in b.u32(0) }
                        stbl.fullBox("stsc", version: 0, flags: 0) { b in b.u32(0) }
                        stbl.fullBox("stsz", version: 0, flags: 0) { b in b.u32(0); b.u32(0) }
                        stbl.fullBox("stco", version: 0, flags: 0) { b in b.u32(0) }
                    }
                }
            }
        }
    }

    private static func sampleEntry(_ w: inout ByteWriter, _ t: FMP4Track) {
        switch t.media {
        case let .video(codec, width, height, config, colour, pixelAspect):
            w.box(codec.sampleEntry) { b in
                b.zeros(6); b.u16(1)
                b.u16(0); b.u16(0); b.zeros(12)
                b.u16(width); b.u16(height)
                b.u32(0x0048_0000); b.u32(0x0048_0000); b.u32(0); b.u16(1)
                b.zeros(32); b.u16(0x0018); b.u16(0xFFFF)
                b.box(codec.configBox) { c in c.append(config) }
                if let (primaries, transfer, matrix, fullRange) = colour {
                    b.box("colr") { c in
                        c.fourCC("nclx"); c.u16(primaries); c.u16(transfer); c.u16(matrix); c.u8(fullRange ? 0x80 : 0)
                    }
                }
                if let (h, v) = pixelAspect { b.box("pasp") { c in c.u32(h); c.u32(v) } }
            }
        case let .audio(codec, sampleRate, channels, config):
            let type = codec == .aac ? "mp4a" : codec == .ac3 ? "ac-3" : "ec-3"
            w.box(type) { b in
                b.zeros(6); b.u16(1)
                b.zeros(8)
                b.u16(codec == .aac ? channels : 2); b.u16(16); b.u16(0); b.u16(0)
                b.u32(min(sampleRate, 65535) << 16)
                switch codec {
                case .aac: esds(&b, asc: config, trackID: t.id)
                case .ac3: b.box("dac3") { c in c.append(config) }
                case .eac3: b.box("dec3") { c in c.append(config) }
                }
            }
        }
    }

    private static func esds(_ w: inout ByteWriter, asc: [UInt8], trackID: Int) {
        func descriptor(_ tag: Int, _ body: [UInt8]) -> [UInt8] {
            var d = ByteWriter()
            d.u8(tag)
            d.u8(0x80); d.u8(0x80); d.u8(0x80); d.u8(body.count)
            d.append(body)
            return d.bytes
        }
        var dcd = ByteWriter()
        dcd.u8(0x40); dcd.u8(0x15); dcd.u24(0); dcd.u32(0); dcd.u32(0)
        dcd.append(descriptor(0x05, asc))
        var es = ByteWriter()
        es.u16(trackID); es.u8(0)
        es.append(descriptor(0x04, dcd.bytes))
        es.append(descriptor(0x06, [0x02]))
        w.fullBox("esds", version: 0, flags: 0) { b in b.append(descriptor(0x03, es.bytes)) }
    }

    /// One fragment: a moof with a traf per track, then a single mdat holding every track's samples in order.
    static func mediaSegment(sequence: Int, tracks: [(id: Int, baseDecodeTime: Int64, samples: [FMP4Sample], isVideo: Bool)]) -> [UInt8] {
        func moof(dataOffsets: [Int]) -> [UInt8] {
            var w = ByteWriter()
            w.box("moof") { moof in
                moof.fullBox("mfhd", version: 0, flags: 0) { b in b.u32(sequence) }
                for (i, t) in tracks.enumerated() {
                    moof.box("traf") { traf in
                        traf.fullBox("tfhd", version: 0, flags: 0x02_0000) { b in b.u32(t.id) }  // default-base-is-moof
                        traf.fullBox("tfdt", version: 1, flags: 0) { b in b.u64(t.baseDecodeTime) }
                        // data-offset, duration, size; video adds per-sample flags and composition offsets.
                        let flags = t.isVideo ? 0x000F01 : 0x000301
                        traf.fullBox("trun", version: 1, flags: flags) { b in
                            b.u32(t.samples.count)
                            b.u32(dataOffsets[i])
                            for s in t.samples {
                                b.u32(s.duration)
                                b.u32(s.data.count)
                                if t.isVideo {
                                    b.u32(s.isSync ? 0x0200_0000 : 0x0101_0000)
                                    b.u32(UInt32(bitPattern: Int32(clamping: s.compositionOffset)))
                                }
                            }
                        }
                    }
                }
            }
            return w.bytes
        }
        let moofSize = moof(dataOffsets: Array(repeating: 0, count: tracks.count)).count
        var offsets: [Int] = []
        var running = moofSize + 8
        for t in tracks {
            offsets.append(running)
            running += t.samples.reduce(0) { $0 + $1.data.count }
        }
        var out = moof(dataOffsets: offsets)
        let payload = tracks.reduce(0) { $0 + $1.samples.reduce(0) { $0 + $1.data.count } }
        var mdat = ByteWriter()
        mdat.u32(8 + payload)
        mdat.fourCC("mdat")
        out += mdat.bytes
        out.reserveCapacity(out.count + payload)
        for t in tracks { for s in t.samples { out += s.data } }
        return out
    }
}
