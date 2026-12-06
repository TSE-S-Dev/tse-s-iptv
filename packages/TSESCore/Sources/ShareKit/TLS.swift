import CryptoKit
import Foundation
import Network
import Security

/// HTTPS for Share to Mac. The Apple TV makes its own self-signed certificate (P-256) once and keeps it
/// in the Keychain, so its fingerprint stays the same. TSE-S Dock records that fingerprint when it pairs
/// and from then on talks only to a server presenting the same certificate.
public enum ShareTLS {
    /// SHA-256 of the certificate, lowercase hex.
    public static func fingerprint(of certificateDER: Data) -> String {
        SHA256.hash(data: certificateDER).map { String(format: "%02x", $0) }.joined()
    }

    /// "AB:CD:EF:…" (first 8 bytes), short enough to compare by eye on the TV and the Mac.
    public static func shortFingerprint(_ fingerprint: String) -> String {
        let hex = Array(fingerprint.uppercased().prefix(16))
        return stride(from: 0, to: hex.count, by: 2).map { String(hex[$0..<min($0 + 2, hex.count)]) }.joined(separator: ":")
    }

    /// Leaf certificate fingerprint from a server trust.
    public static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        return fingerprint(of: SecCertificateCopyData(leaf) as Data)
    }
}

public enum ShareTLSError: Error, LocalizedError {
    case keychain(String, OSStatus)
    case key(String)

    public var errorDescription: String? {
        switch self {
        case .keychain(let step, let status): "Couldn't set up HTTPS (\(step), \(status))."
        case .key(let message): "Couldn't set up HTTPS: \(message)"
        }
    }
}

/// The Apple TV's TLS identity: a Keychain private key plus its self-signed certificate.
public final class ShareIdentity: @unchecked Sendable {
    public let identity: SecIdentity
    public let certificateDER: Data
    public let fingerprint: String

    init(identity: SecIdentity, certificateDER: Data) {
        self.identity = identity
        self.certificateDER = certificateDER
        fingerprint = ShareTLS.fingerprint(of: certificateDER)
    }

    /// TLS 1.2+ server options presenting this identity.
    public func serverOptions() -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let sec = options.securityProtocolOptions
        if let id = sec_identity_create(identity) { sec_protocol_options_set_local_identity(sec, id) }
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        return options
    }

    /// Returns the identity saved under `label`, making one the first time.
    public static func loadOrCreate(label: String, commonName: String) throws -> ShareIdentity {
        if let existing = load(label: label) { return existing }
        delete(label: label)  // half-made leftovers (a key without its certificate)
        try create(label: label, commonName: commonName)
        guard let made = load(label: label) else { throw ShareTLSError.keychain("find identity", errSecItemNotFound) }
        return made
    }

    /// Removes the key and certificate, so the next `loadOrCreate` makes a new certificate. Each item is
    /// deleted by reference after checking its label, never by a broad query.
    public static func delete(label: String) {
        for cert in keys(label: label).flatMap({ certificates(publicKeyHash: $0.hash) }) {
            SecItemDelete([kSecClass: kSecClassCertificate, kSecValueRef: cert] as CFDictionary)
        }
        for key in keys(label: label) {
            SecItemDelete([kSecClass: kSecClassKey, kSecValueRef: key.ref] as CFDictionary)
        }
    }

    /// Finds our key by its tag, the certificate for that key (the Keychain records the same public-key
    /// hash on both; macOS ignores a certificate's label), then the identity built on that certificate.
    private static func load(label: String) -> ShareIdentity? {
        guard let key = keys(label: label).first, let cert = certificates(publicKeyHash: key.hash).first else { return nil }
        let der = SecCertificateCopyData(cert) as Data
        var refs: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecReturnRef: true, kSecMatchLimit: kSecMatchLimitAll]
        guard SecItemCopyMatching(query as CFDictionary, &refs) == errSecSuccess, let all = refs as? [SecIdentity] else { return nil }
        for identity in all {
            var c: SecCertificate?
            if SecIdentityCopyCertificate(identity, &c) == errSecSuccess, let c, SecCertificateCopyData(c) as Data == der {
                return ShareIdentity(identity: identity, certificateDER: der)
            }
        }
        return nil
    }

    private static func matching(_ query: [CFString: Any]) -> [[String: Any]] {
        var q = query
        q[kSecReturnRef] = true
        q[kSecReturnAttributes] = true
        q[kSecMatchLimit] = kSecMatchLimitAll
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return [] }
        return out as? [[String: Any]] ?? []
    }

    private static func certificates(publicKeyHash: Data) -> [SecCertificate] {
        matching([kSecClass: kSecClassCertificate, kSecAttrPublicKeyHash: publicKeyHash])
            .filter { $0[kSecAttrPublicKeyHash as String] as? Data == publicKeyHash }
            .compactMap { $0[kSecValueRef as String] }
            .map { $0 as! SecCertificate }  // swiftlint:disable:this force_cast
    }

    /// Our private keys (by exact tag), with the public-key hash the Keychain stores for each.
    private static func keys(label: String) -> [(ref: SecKey, hash: Data)] {
        let tag = Data(label.utf8)
        return matching([kSecClass: kSecClassKey, kSecAttrApplicationTag: tag])
            .filter { $0[kSecAttrApplicationTag as String] as? Data == tag }
            .compactMap { attrs -> (SecKey, Data)? in
                guard let ref = attrs[kSecValueRef as String], let hash = attrs[kSecAttrApplicationLabel as String] as? Data else { return nil }
                return (ref as! SecKey, hash)  // swiftlint:disable:this force_cast
            }
    }

    private static func create(label: String, commonName: String) throws {
        var error: Unmanaged<CFError>?
        let keyAttributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [
                kSecAttrIsPermanent: true,
                kSecAttrLabel: label,
                kSecAttrApplicationTag: Data(label.utf8),
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ] as [CFString: Any],
        ]
        guard let privateKey = SecKeyCreateRandomKey(keyAttributes as CFDictionary, &error) else {
            throw ShareTLSError.key(error?.takeRetainedValue().localizedDescription ?? "key")
        }
        let der = try SelfSignedCertificate.make(privateKey: privateKey, commonName: commonName)
        guard let cert = SecCertificateCreateWithData(nil, der as CFData) else { throw ShareTLSError.key("certificate") }
        let status = SecItemAdd([kSecClass: kSecClassCertificate, kSecValueRef: cert, kSecAttrLabel: label] as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw ShareTLSError.keychain("save certificate", status) }
    }
}

/// Builds a minimal X.509 v3 certificate, signed by its own P-256 key (ECDSA with SHA-256).
enum SelfSignedCertificate {
    static let ecdsaWithSHA256 = "1.2.840.10045.4.3.2"

    static func make(privateKey: SecKey, commonName: String, now: Date = Date()) throws -> Data {
        guard let publicKey = SecKeyCopyPublicKey(privateKey),
              let point = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else { throw ShareTLSError.key("public key") }
        var serial = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial)
        serial[0] &= 0x7F  // positive

        let name = DER.seq(DER.set(DER.seq(DER.oid("2.5.4.3"), DER.utf8(commonName))))
        let tbs = DER.seq(
            DER.explicit(0, DER.int([2])),  // v3
            DER.int(serial),
            DER.seq(DER.oid(ecdsaWithSHA256)),
            name,
            DER.seq(DER.utcTime(now.addingTimeInterval(-86_400)), DER.utcTime(now.addingTimeInterval(20 * 365 * 86_400))),
            name,
            DER.seq(DER.seq(DER.oid("1.2.840.10045.2.1"), DER.oid("1.2.840.10045.3.1.7")), DER.bitString(point)),
            DER.explicit(3, DER.seq(
                DER.seq(DER.oid("2.5.29.19"), DER.octet(DER.seq())),  // basicConstraints: not a CA
                DER.seq(DER.oid("2.5.29.37"), DER.octet(DER.seq(DER.oid("1.3.6.1.5.5.7.3.1"))))  // serverAuth
            ))
        )
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, .ecdsaSignatureMessageX962SHA256, tbs as CFData, &error) as Data? else {
            throw ShareTLSError.key(error?.takeRetainedValue().localizedDescription ?? "signature")
        }
        return DER.seq(tbs, DER.seq(DER.oid(ecdsaWithSHA256)), DER.bitString(signature))
    }
}

/// Just enough DER for the certificate above.
enum DER {
    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var d = Data([tag])
        d.append(length(content.count))
        d.append(content)
        return d
    }

    static func length(_ n: Int) -> Data {
        if n < 0x80 { return Data([UInt8(n)]) }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func seq(_ parts: Data...) -> Data { tlv(0x30, parts.reduce(Data(), +)) }
    static func set(_ parts: Data...) -> Data { tlv(0x31, parts.reduce(Data(), +)) }
    static func explicit(_ n: UInt8, _ content: Data) -> Data { tlv(0xA0 | n, content) }
    static func octet(_ content: Data) -> Data { tlv(0x04, content) }
    static func utf8(_ s: String) -> Data { tlv(0x0C, Data(s.utf8)) }
    static func bitString(_ content: Data) -> Data { tlv(0x03, Data([0]) + content) }

    static func int(_ bytes: [UInt8]) -> Data {
        var b = bytes.isEmpty ? [0] : bytes
        while b.count > 1 && b[0] == 0 && b[1] < 0x80 { b.removeFirst() }
        if b[0] & 0x80 != 0 { b.insert(0, at: 0) }
        return tlv(0x02, Data(b))
    }

    static func oid(_ dotted: String) -> Data {
        let parts = dotted.split(separator: ".").compactMap { UInt64($0) }
        var out: [UInt8] = [UInt8(parts[0] * 40 + parts[1])]
        for var v in parts.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(v & 0x7F)]
            v >>= 7
            while v > 0 { chunk.insert(UInt8(v & 0x7F) | 0x80, at: 0); v >>= 7 }
            out += chunk
        }
        return tlv(0x06, Data(out))
    }

    static func utcTime(_ date: Date) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyMMddHHmmss'Z'"
        return tlv(0x17, Data(f.string(from: date).utf8))
    }
}

/// URLSession delegate for TSE-S Dock: accepts the Apple TV's self-signed certificate only if its
/// fingerprint matches the pinned one. With nothing pinned (pairing), it accepts and records it.
public final class TLSPinning: NSObject, URLSessionDelegate, @unchecked Sendable {
    public let pinned: String?
    private let lock = NSLock()
    private var _observed: String?

    public init(pinned: String?) { self.pinned = pinned }

    /// The fingerprint the server presented on the last connection.
    public var observed: String? { lock.withLock { _observed } }
    /// True if the server presented a different certificate from the pinned one.
    public var mismatched: Bool { lock.withLock { pinned != nil && _observed != nil && _observed != pinned } }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (disposition, credential) = evaluate(challenge)
        completionHandler(disposition, credential)
    }

    public func evaluate(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        guard let fp = ShareTLS.fingerprint(of: trust) else { return (.cancelAuthenticationChallenge, nil) }
        lock.withLock { _observed = fp }
        if let pinned, pinned != fp { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}
