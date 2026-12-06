import CryptoKit
import Foundation
import RecordKit

/// The JSON shapes on the wire, shared by the Apple TV server and TSE-S Dock.
public enum ShareAPI {
    public static let bonjourType = "_tse-s-iptv._tcp"
    public static let defaultPort: UInt16 = 8765
    public static let cookieName = "tses_session"
    public static let version = 1
    /// Bonjour TXT key holding the share revision (see `revision(items:jobs:)`).
    public static let revisionKey = "rev"

    public struct Info: Codable, Sendable, Equatable {
        public var name: String
        public var version: Int
        public var app: String
        /// The current share revision. Missing from TV builds before revisions existed.
        public var rev: String?
        public init(name: String, version: Int = ShareAPI.version, app: String = "TSE-S IPTV", rev: String? = nil) {
            self.name = name; self.version = version; self.app = app; self.rev = rev
        }
    }

    /// A short token that changes whenever something TSE-S Dock acts on changes: an item appears, finishes or
    /// goes, or a scheduled recording is added, changed or accepted. The Apple TV advertises it in its Bonjour
    /// TXT record, which the network can answer while the TV sleeps, so the Dock only connects (and wakes the
    /// TV) when there is something new. Stable across launches: the same content gives the same token.
    public static func revision(items: [MediaItem], jobs: [ScheduleJob]) -> String {
        var lines = items.filter { $0.status == .complete || $0.status == .inProgress }
            .map { "i \($0.id) \($0.status.rawValue)" }
        lines += jobs.map { "j \($0.id) \(Int($0.start.timeIntervalSince1970)) \(Int($0.end.timeIntervalSince1970))" }
        let digest = SHA256.hash(data: Data(lines.sorted().joined(separator: "\n").utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    public struct PairRequest: Codable, Sendable {
        public var pin: String
        /// Set by TSE-S Dock to pair permanently; browsers leave it out and get a 12-hour session.
        public var deviceName: String?
        public init(pin: String, deviceName: String? = nil) { self.pin = pin; self.deviceName = deviceName }
    }

    /// TSE-S Dock asks the Apple TV to put its PIN on screen before the user types it on the Mac.
    public struct ShowPINRequest: Codable, Sendable {
        public var deviceName: String
        public init(deviceName: String) { self.deviceName = deviceName }
    }

    public struct PairResponse: Codable, Sendable {
        public var token: String
        public init(token: String) { self.token = token }
    }

    public struct Item: Codable, Sendable, Identifiable, Equatable {
        public var id: String
        public var kind: String
        public var title: String
        public var subtitle: String?
        public var channelName: String?
        public var description: String?
        public var artworkURL: URL?
        public var fileName: String
        public var size: Int64
        public var duration: Double?
        public var createdAt: Date
        public var status: String
        public var copiedToMac: Bool

        public init(_ m: MediaItem) {
            id = m.id; kind = m.kind.rawValue; title = m.title; subtitle = m.subtitle; channelName = m.channelName
            description = m.programmeDescription; artworkURL = m.artworkURL; fileName = m.suggestedFileName
            size = m.fileSize; duration = m.duration; createdAt = m.createdAt; status = m.status.rawValue; copiedToMac = m.copiedToMac
        }
    }

    public struct ItemsResponse: Codable, Sendable {
        public var items: [Item]
        public init(items: [Item]) { self.items = items }
    }

    /// A scheduled recording handed to TSE-S Dock, with the stream URL it should record.
    /// Only sent to paired, authenticated devices on the local network.
    public struct ScheduleJob: Codable, Sendable, Identifiable, Equatable {
        public var id: String
        public var channelName: String
        public var title: String
        public var description: String?
        public var streamURL: URL
        public var userAgent: String
        public var start: Date
        public var end: Date
        public init(id: String, channelName: String, title: String, description: String?, streamURL: URL, userAgent: String, start: Date, end: Date) {
            self.id = id; self.channelName = channelName; self.title = title; self.description = description
            self.streamURL = streamURL; self.userAgent = userAgent; self.start = start; self.end = end
        }
    }

    public struct ScheduleResponse: Codable, Sendable {
        public var jobs: [ScheduleJob]
        public init(jobs: [ScheduleJob]) { self.jobs = jobs }
    }

    /// Sent by TSE-S Dock to accept jobs (so the Apple TV doesn't record them too).
    public struct ScheduleAccept: Codable, Sendable {
        public var accepted: [String]
        public init(accepted: [String]) { self.accepted = accepted }
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
