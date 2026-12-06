import CryptoKit
import Foundation
import Security

/// Only answer on the local network: refuse requests from non-private IP ranges.
public enum LocalNetworkPolicy {
    public static func isLocal(_ address: String) -> Bool {
        var host = address
        if let pct = host.firstIndex(of: "%") { host = String(host[..<pct]) }  // strip IPv6 zone (fe80::1%en0)
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.lowercased().hasPrefix("::ffff:") { host = String(host.dropFirst(7)) }

        let v4 = host.split(separator: ".").compactMap { UInt8($0) }
        if v4.count == 4 && host.split(separator: ".").count == 4 {
            switch (v4[0], v4[1]) {
            case (10, _), (127, _): return true
            case (172, 16...31): return true
            case (192, 168): return true
            case (169, 254): return true  // link-local
            default: return false
            }
        }
        let lower = host.lowercased()
        if lower == "::1" { return true }
        if lower.hasPrefix("fe8") || lower.hasPrefix("fe9") || lower.hasPrefix("fea") || lower.hasPrefix("feb") { return true }  // fe80::/10
        if lower.hasPrefix("fc") || lower.hasPrefix("fd") { return true }  // fc00::/7 unique local
        return false
    }
}

/// PIN pairing: a 6-digit PIN, 5 wrong tries locks it for 5 minutes, tokens are random 256-bit values.
/// Browser sessions last 12 hours; paired Macs (TSE-S Dock) keep a long-lived token until removed.
public final class PairingManager: @unchecked Sendable {
    public struct PairedDevice: Codable, Sendable, Hashable, Identifiable {
        public var id: String { tokenHash }
        public var name: String
        public var tokenHash: String
        public var pairedAt: Date
        public var lastSeen: Date
    }

    public enum PairResult: Equatable, Sendable {
        case token(String)
        case wrongPIN(remainingTries: Int)
        case locked(until: Date)
    }

    public enum Event: Sendable {
        case pinChanged
        case paired(deviceName: String?)
        case unpaired
    }

    /// Called on the caller's thread after the PIN or the paired devices change. Set it once, before use.
    public var onChange: (@Sendable (Event) -> Void)?

    public static let maxTries = 5
    public static let lockDuration: TimeInterval = 5 * 60
    public static let sessionLifetime: TimeInterval = 12 * 3600

    private let lock = NSLock()
    private let defaults: UserDefaults?
    private let now: @Sendable () -> Date
    public private(set) var pin: String
    private var failures = 0
    private var lockedUntil: Date?
    private var sessions: [String: Date] = [:]  // token → expiry
    private var devices: [PairedDevice] = []

    public init(defaults: UserDefaults? = .standard, pin: String? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        self.pin = pin ?? Self.randomPIN()
        if let data = defaults?.data(forKey: "tse-s-iptv.pairedDevices"),
           let saved = try? JSONDecoder().decode([PairedDevice].self, from: data) {
            devices = saved
        }
    }

    public static func randomPIN() -> String {
        String(format: "%06d", Int.random(in: 0...999_999))
    }

    public static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess { for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) } }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func hash(_ token: String) -> String {
        // Store a SHA-256 so the raw token never sits in UserDefaults.
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func regeneratePIN() {
        lock.withLock { pin = Self.randomPIN(); failures = 0; lockedUntil = nil }
        onChange?(.pinChanged)
    }

    /// Exchanges the PIN for a token. `persistentDeviceName` pairs a Mac for good.
    public func pair(pin attempt: String, persistentDeviceName: String? = nil) -> PairResult {
        let result = pairLocked(pin: attempt, persistentDeviceName: persistentDeviceName)
        if case .token = result { onChange?(.paired(deviceName: persistentDeviceName)) }
        return result
    }

    private func pairLocked(pin attempt: String, persistentDeviceName: String?) -> PairResult {
        lock.withLock {
            let t = now()
            if let until = lockedUntil, t < until { return .locked(until: until) }
            if lockedUntil != nil { lockedUntil = nil; failures = 0 }
            guard constantTimeEquals(attempt.trimmingCharacters(in: .whitespaces), pin) else {
                failures += 1
                if failures >= Self.maxTries {
                    let until = t.addingTimeInterval(Self.lockDuration)
                    lockedUntil = until
                    return .locked(until: until)
                }
                return .wrongPIN(remainingTries: Self.maxTries - failures)
            }
            failures = 0
            let token = Self.randomToken()
            if let name = persistentDeviceName {
                devices.append(PairedDevice(name: name, tokenHash: Self.hash(token), pairedAt: t, lastSeen: t))
                persist()
            } else {
                sessions[token] = t.addingTimeInterval(Self.sessionLifetime)
            }
            return .token(token)
        }
    }

    public func isValid(token: String?) -> Bool {
        guard let token, !token.isEmpty else { return false }
        return lock.withLock {
            let t = now()
            sessions = sessions.filter { $0.value > t }
            if sessions[token] != nil { return true }
            let h = Self.hash(token)
            if let i = devices.firstIndex(where: { $0.tokenHash == h }) {
                devices[i].lastSeen = t
                return true
            }
            return false
        }
    }

    public var pairedDevices: [PairedDevice] { lock.withLock { devices } }

    public func unpair(_ device: PairedDevice) {
        lock.withLock { devices.removeAll { $0.tokenHash == device.tokenHash }; persist() }
        onChange?(.unpaired)
    }

    public func endAllSessions() { lock.withLock { sessions.removeAll() } }

    private func persist() {
        if let data = try? JSONEncoder().encode(devices) { defaults?.set(data, forKey: "tse-s-iptv.pairedDevices") }
    }

    private func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}
