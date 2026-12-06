// Turns a .ts recording into .mp4 with FFmpeg's libavformat, copying the streams without
// re-encoding. Video and audio are kept; subtitles, teletext and data streams have no place in MP4.

#if canImport(Libavformat)
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import RecordKit

public struct FFRemuxer: Remuxer {
    public init() {}

    public func remux(_ input: URL, to output: URL) async throws {
        // Copying a long recording takes a while: keep it off the main actor.
        try await Task.detached(priority: .utility) {
            do {
                try Self.run(input.path, output.path)
            } catch {
                try? FileManager.default.removeItem(at: output)
                throw error
            }
        }.value
    }

    struct Failure: LocalizedError {
        let step: String
        let code: Int32
        var errorDescription: String? { "MP4 conversion failed at \(step) (\(code))" }
    }

    private static let noPTS = Int64.min  // AV_NOPTS_VALUE

    static func run(_ inPath: String, _ outPath: String) throws {
        var inCtx: UnsafeMutablePointer<AVFormatContext>?
        var r = avformat_open_input(&inCtx, inPath, nil, nil)
        guard r >= 0, let ic = inCtx else { throw Failure(step: "open", code: r) }
        defer { avformat_close_input(&inCtx) }
        r = avformat_find_stream_info(ic, nil)
        guard r >= 0 else { throw Failure(step: "probe", code: r) }

        var outCtx: UnsafeMutablePointer<AVFormatContext>?
        r = avformat_alloc_output_context2(&outCtx, nil, "mp4", outPath)
        guard r >= 0, let oc = outCtx else { throw Failure(step: "output", code: r) }
        defer {
            if oc.pointee.pb != nil { avio_closep(&oc.pointee.pb) }
            avformat_free_context(oc)
        }

        // Map input streams to output streams; -1 drops the stream.
        let count = Int(ic.pointee.nb_streams)
        var map = [Int32](repeating: -1, count: count)
        for i in 0..<count {
            guard let s = ic.pointee.streams[i], let par = s.pointee.codecpar else { continue }
            let type = par.pointee.codec_type
            guard type == AVMEDIA_TYPE_VIDEO || type == AVMEDIA_TYPE_AUDIO,
                  par.pointee.codec_id != AV_CODEC_ID_NONE,
                  avformat_query_codec(oc.pointee.oformat, par.pointee.codec_id, FF_COMPLIANCE_NORMAL) == 1,
                  let os = avformat_new_stream(oc, nil) else { continue }
            r = avcodec_parameters_copy(os.pointee.codecpar, par)
            guard r >= 0 else { throw Failure(step: "stream", code: r) }
            // Let the MP4 muxer pick the tag, except HEVC: Apple's players need 'hvc1', not 'hev1'.
            os.pointee.codecpar.pointee.codec_tag = par.pointee.codec_id == AV_CODEC_ID_HEVC ? fourCC("hvc1") : 0
            os.pointee.time_base = s.pointee.time_base
            map[i] = os.pointee.index
        }
        guard map.contains(where: { $0 >= 0 }) else { throw Failure(step: "streams", code: -1) }

        r = avio_open(&oc.pointee.pb, outPath, AVIO_FLAG_WRITE)
        guard r >= 0 else { throw Failure(step: "create file", code: r) }
        var opts: OpaquePointer?
        av_dict_set(&opts, "movflags", "+faststart", 0)  // index at the front, so playback starts at once
        r = avformat_write_header(oc, &opts)
        av_dict_free(&opts)
        guard r >= 0 else { throw Failure(step: "header", code: r) }

        var packet = av_packet_alloc()
        guard let pkt = packet else { throw Failure(step: "packet", code: -1) }
        defer { av_packet_free(&packet) }

        // The file starts at 0. A recording that reconnected can restart its clock: when any stream steps
        // back (or leaps ahead), shift everything after it so time keeps moving forward. The shift is in
        // seconds and applies to every stream, so audio stays in sync.
        var offset: Double?
        var lastTime = -Double.infinity
        var streamLast = [Double](repeating: -.infinity, count: count)
        var lastDTS = [Int64](repeating: noPTS, count: count)
        var written = 0

        while av_read_frame(ic, pkt) >= 0 {
            defer { av_packet_unref(pkt) }
            let si = Int(pkt.pointee.stream_index)
            guard si < count, map[si] >= 0, let ins = ic.pointee.streams[si],
                  let os = oc.pointee.streams[Int(map[si])] else { continue }
            let inTB = ins.pointee.time_base
            let tbSeconds = Double(inTB.num) / Double(inTB.den)

            let stamp = pkt.pointee.dts != noPTS ? pkt.pointee.dts : pkt.pointee.pts
            if stamp != noPTS {
                let t = Double(stamp) * tbSeconds
                if offset == nil { offset = -t }
                if let o = offset, streamLast[si].isFinite, t + o < streamLast[si] - 0.5 || t + o > streamLast[si] + 30 {
                    offset = lastTime - t + 0.04
                }
                let now = t + (offset ?? 0)
                streamLast[si] = now
                lastTime = max(lastTime, now)
            }
            if let offset, offset != 0 {
                let shift = Int64((offset / tbSeconds).rounded())
                if pkt.pointee.pts != noPTS { pkt.pointee.pts += shift }
                if pkt.pointee.dts != noPTS { pkt.pointee.dts += shift }
            }

            av_packet_rescale_ts(pkt, inTB, os.pointee.time_base)
            // MP4 needs strictly increasing decode times per stream: drop the odd duplicate.
            let dts = pkt.pointee.dts
            if dts != noPTS {
                if lastDTS[si] != noPTS, dts <= lastDTS[si] { continue }
                lastDTS[si] = dts
            }
            pkt.pointee.stream_index = map[si]
            pkt.pointee.pos = -1
            if av_interleaved_write_frame(oc, pkt) >= 0 { written += 1 }
        }

        r = av_write_trailer(oc)
        guard r >= 0, written > 0 else { throw Failure(step: "finish", code: r) }
    }

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }
}
#endif
