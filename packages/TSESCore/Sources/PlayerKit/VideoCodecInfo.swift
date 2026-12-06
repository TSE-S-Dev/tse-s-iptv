import AVFoundation
import CoreMedia

/// The video codec of an asset, named the way people know it ("H.264 High 10 (10-bit)", "HEVC Main 10",
/// "Dolby Vision"), and whether this device can decode it.
struct VideoCodecInfo: Sendable {
    var name: String
    var decodable: Bool
    /// For the stats overlay, to see why a picture won't show: tier, level, bit depth, parameter sets, Dolby Vision.
    var details: [String] = []

    static func load(from asset: AVAsset) async -> VideoCodecInfo? {
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), let track = tracks.first else { return nil }
        let formats = (try? await track.load(.formatDescriptions)) ?? []
        let decodable = (try? await track.load(.isDecodable)) ?? true
        let playable = (try? await track.load(.isPlayable)) ?? true
        guard let format = formats.first else { return VideoCodecInfo(name: "unknown", decodable: decodable) }
        var details = describeDetails(format)
        let dims = CMVideoFormatDescriptionGetDimensions(format)
        details.append("Coded size: \(dims.width)×\(dims.height)\(tracks.count > 1 ? " · \(tracks.count) video tracks" : "")")
        details.append("Decodable: \(decodable ? "yes" : "no") · Playable: \(playable ? "yes" : "no")")
        return VideoCodecInfo(name: describe(format), decodable: decodable, details: details)
    }

    /// The HEVC configuration (hvcC) in full, and any Dolby Vision configuration (dvcC/dvvC).
    static func describeDetails(_ format: CMFormatDescription) -> [String] {
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
            as? [String: Any] ?? [:]
        var lines: [String] = []
        lines.append("Sample entry: \(fourCCString(CMFormatDescriptionGetMediaSubType(format))) · boxes: \(atoms.keys.sorted().joined(separator: " "))")
        if let d = atoms["hvcC"] as? Data, d.count >= 23 {
            let b = [UInt8](d)
            let tier = (b[1] >> 5) & 1 == 1 ? "High" : "Main"
            let level = Double(b[12]) / 30
            let chroma = ["4:0:0", "4:2:0", "4:2:2", "4:4:4"][Int(b[16] & 3)]
            let depth = Int(b[17] & 7) + 8
            var counts: [Int: Int] = [:]
            var i = 23
            for _ in 0..<Int(b[22]) {
                guard i + 3 <= b.count else { break }
                let type = Int(b[i] & 0x3F)
                let n = Int(b[i + 1]) << 8 | Int(b[i + 2])
                i += 3
                for _ in 0..<n {
                    guard i + 2 <= b.count else { break }
                    i += 2 + (Int(b[i]) << 8 | Int(b[i + 1]))
                }
                counts[type, default: 0] += n
            }
            lines.append(String(format: "HEVC %@ tier, level %.1f, %@ %d-bit", tier, level, chroma, depth))
            lines.append("Parameter sets VPS/SPS/PPS: \(counts[32] ?? 0)/\(counts[33] ?? 0)/\(counts[34] ?? 0)")
        }
        for key in ["dvcC", "dvvC", "dvwC"] {
            if let d = atoms[key] as? Data, d.count >= 4 {
                let b = [UInt8](d)
                let profile = Int(b[2] >> 1)
                let level = Int((b[2] & 1) << 5 | b[3] >> 3)
                let rpu = (b[3] >> 2) & 1, el = (b[3] >> 1) & 1, bl = b[3] & 1
                lines.append("Dolby Vision profile \(profile), level \(level) (RPU \(rpu), EL \(el), BL \(bl))")
            }
        }
        return lines
    }

    static func describe(_ format: CMFormatDescription) -> String {
        let fourCC = fourCCString(CMFormatDescriptionGetMediaSubType(format))
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
            as? [String: Any]
        switch fourCC {
        case "avc1", "avc3":
            guard let avcC = atoms?["avcC"] as? Data, avcC.count > 1 else { return "H.264" }
            switch avcC[avcC.startIndex + 1] {
            case 66: return "H.264 Baseline"
            case 77: return "H.264 Main"
            case 100: return "H.264 High"
            case 110: return "H.264 High 10 (10-bit)"
            case 122: return "H.264 High 4:2:2"
            case 244: return "H.264 High 4:4:4"
            case let p: return "H.264 (profile \(p))"
            }
        case "hvc1", "hev1":
            let tag = fourCC == "hev1" ? " (hev1)" : ""
            guard let hvcC = atoms?["hvcC"] as? Data, hvcC.count > 1 else { return "HEVC" + tag }
            switch hvcC[hvcC.startIndex + 1] & 0x1F {
            case 1: return "HEVC Main" + tag
            case 2: return "HEVC Main 10" + tag
            case 4: return "HEVC Range Extensions" + tag
            case let p: return "HEVC (profile \(p))" + tag
            }
        case "dvh1", "dvhe", "dva1", "dvav": return "Dolby Vision"
        case "mp4v": return "MPEG-4 Part 2 (DivX/Xvid)"
        case "mp2v", "mp1v": return "MPEG-2"
        case "vp09": return "VP9"
        case "av01": return "AV1"
        case "jpeg": return "Motion JPEG"
        default: return fourCC
        }
    }

    static func fourCCString(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "\(code)"
    }
}
