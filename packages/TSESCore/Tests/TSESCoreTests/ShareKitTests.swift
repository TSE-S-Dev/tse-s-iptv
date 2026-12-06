import Foundation
import Testing
import RecordKit
@testable import ShareKit

@Suite("HTTP parsing")
struct HTTPTests {
    @Test func parsesRequestWithBody() throws {
        let raw = "POST /api/pair?x=1 HTTP/1.1\r\nHost: tv.local\r\nContent-Type: application/json\r\nContent-Length: 15\r\nCookie: a=1; tses_session=abc\r\n\r\n{\"pin\":\"12345\"}"
        guard case .complete(let req, let consumed) = HTTPParser.parse(Data(raw.utf8)) else { Issue.record("not parsed"); return }
        #expect(req.method == "POST")
        #expect(req.path == "/api/pair")
        #expect(req.query["x"] == "1")
        #expect(req.header("content-type") == "application/json")
        #expect(req.cookies["tses_session"] == "abc")
        #expect(String(decoding: req.body, as: UTF8.self) == "{\"pin\":\"12345\"}")
        #expect(consumed == raw.utf8.count)
        #expect(req.pathComponents == ["api", "pair"])
    }

    @Test func incompleteAndInvalid() {
        if case .incomplete = HTTPParser.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)) {} else { Issue.record("expected incomplete") }
        if case .incomplete = HTTPParser.parse(Data("POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc".utf8)) {} else { Issue.record("expected incomplete body") }
        if case .invalid = HTTPParser.parse(Data("GARBAGE\r\n\r\n".utf8)) {} else { Issue.record("expected invalid") }
        if case .invalid = HTTPParser.parse(Data("POST / HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n".utf8)) {} else { Issue.record("body too big") }
    }

    @Test func byteRanges() {
        #expect(ByteRange.parse(nil, fileSize: 1000) == .some(nil))
        #expect(ByteRange.parse("bytes=0-99", fileSize: 1000) == ByteRange(start: 0, end: 99))
        #expect(ByteRange.parse("bytes=500-", fileSize: 1000) == ByteRange(start: 500, end: 999))
        #expect(ByteRange.parse("bytes=-100", fileSize: 1000) == ByteRange(start: 900, end: 999))
        #expect(ByteRange.parse("bytes=900-5000", fileSize: 1000) == ByteRange(start: 900, end: 999))
        #expect(ByteRange.parse("bytes=1000-", fileSize: 1000) == nil, "unsatisfiable")
        #expect(ByteRange.parse("bytes=50-10", fileSize: 1000) == nil)
    }
}

@Suite("Share security")
struct ShareSecurityTests {
    @Test(arguments: ["192.168.1.20", "10.0.0.5", "172.16.4.4", "172.31.255.1", "127.0.0.1", "169.254.3.3",
                      "::1", "fe80::1%en0", "fd12:3456::1", "::ffff:192.168.0.2"])
    func privateAddressesAllowed(address: String) {
        #expect(LocalNetworkPolicy.isLocal(address))
    }

    @Test(arguments: ["8.8.8.8", "172.32.0.1", "100.64.0.1", "2001:4860:4860::8888", "::ffff:8.8.8.8", "example.com"])
    func publicAddressesRefused(address: String) {
        #expect(!LocalNetworkPolicy.isLocal(address))
    }

    @Test func pinLockoutAfterFiveWrongTries() {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }
        let clock = Clock()
        let p = PairingManager(defaults: nil, pin: "424242", now: { clock.now })
        for remaining in [4, 3, 2, 1] {
            #expect(p.pair(pin: "000000") == .wrongPIN(remainingTries: remaining))
        }
        guard case .locked(let until) = p.pair(pin: "000000") else { Issue.record("should lock"); return }
        #expect(until == clock.now.addingTimeInterval(300))
        if case .locked = p.pair(pin: "424242") {} else { Issue.record("still locked even with the right PIN") }
        clock.now = clock.now.addingTimeInterval(301)
        guard case .token(let token) = p.pair(pin: "424242") else { Issue.record("should pair after lock"); return }
        #expect(token.count == 64, "256-bit hex token")
        #expect(p.isValid(token: token))
        #expect(!p.isValid(token: "nope"))
        clock.now = clock.now.addingTimeInterval(12 * 3600 + 1)
        #expect(!p.isValid(token: token), "browser session expires after 12 hours")
    }

    @Test func pairedMacTokenPersists() {
        let defaults = UserDefaults(suiteName: "test.pair.\(UUID())")!
        let p = PairingManager(defaults: defaults, pin: "111111")
        guard case .token(let token) = p.pair(pin: "111111", persistentDeviceName: "Studio Mac") else { Issue.record("no token"); return }
        let again = PairingManager(defaults: defaults)
        #expect(again.isValid(token: token))
        #expect(again.pairedDevices.map(\.name) == ["Studio Mac"])
        #expect(!(defaults.data(forKey: "tse-s-iptv.pairedDevices").map { String(decoding: $0, as: UTF8.self) } ?? "").contains(token),
                "raw token never stored")
    }
}

struct TestDataSource: ShareDataSource {
    let library: MediaLibrary
    func items() async -> [MediaItem] { await library.all() }
    func item(id: String) async -> MediaItem? { await library.item(id: id) }
    func fileURL(for item: MediaItem) -> URL { library.fileURL(for: item) }
    func delete(id: String) async { await library.delete(id: id) }
    func copiedToMac(id: String) async { await library.update(id: id) { $0.copiedToMac = true } }
    func scheduleJobs() async -> [ShareAPI.ScheduleJob] { [] }
    func acceptSchedule(ids: [String]) async {}
}

@Suite("Share server end to end")
struct ShareServerTests {
    @Test(.timeLimit(.minutes(1))) func pairListDownloadResumeDelete() async throws {
        let root = tempDir()
        let library = MediaLibrary(root: root, index: FileIndexStore(url: root.appendingPathComponent("i.json")))
        var rec = MediaItem(kind: .recording, title: "Late Show", fileExtension: "ts", status: .complete)
        rec.channelName = "Test One"
        let payload = Data((0..<300_000).map { UInt8($0 % 251) })
        rec.fileSize = Int64(payload.count)
        await library.upsert(rec)
        try payload.write(to: library.fileURL(for: rec))

        let pairing = PairingManager(defaults: nil, pin: "246810")
        let server = ShareServer(dataSource: TestDataSource(library: library), pairing: pairing)
        let ports = AsyncStream<UInt16>.makeStream()
        server.onStateChange = { state in
            if case .running(let port) = state { ports.continuation.yield(port); ports.continuation.finish() }
            if case .failed = state { ports.continuation.finish() }
        }
        server.start(port: 0, name: "Test TV \(UUID().uuidString.prefix(4))", idleTimeout: nil)
        var port: UInt16 = 0
        for await p in ports.stream { port = p }
        try #require(port != 0, "server failed to start")
        defer { server.stop() }

        let base = URL(string: "http://127.0.0.1:\(port)")!
        var client = ShareClient(baseURL: base)
        #expect(try await client.info().app == "TSE-S IPTV")

        await #expect(throws: ShareClientError.self) { try await client.items() }
        await #expect(throws: ShareClientError.self) { try await client.pair(pin: "000000", deviceName: "Mac") }
        client.token = try await client.pair(pin: "246810", deviceName: "Mac")

        let items = try await client.items()
        #expect(items.map(\.title) == ["Late Show"])
        #expect(items[0].size == Int64(payload.count))

        // Simulate an interrupted transfer: a partial file exists, the download resumes with Range.
        let dest = tempDir().appendingPathComponent(items[0].fileName)
        try payload.prefix(100_000).write(to: dest.appendingPathExtension("part"))
        let saved = try await ResumableDownload(request: client.fileRequest(id: rec.id), destination: dest).run()
        #expect(try Data(contentsOf: saved) == payload)

        // Range request straight to the server.
        var req = client.fileRequest(id: rec.id)
        req.setValue("bytes=10-19", forHTTPHeaderField: "Range")
        let (slice, resp) = try await URLSession.shared.data(for: req)
        #expect((resp as? HTTPURLResponse)?.statusCode == 206)
        #expect(slice == payload[10...19])

        try await client.markCopied(id: rec.id)
        #expect(await library.item(id: rec.id)?.copiedToMac == true)

        let revBefore = try await client.info().rev
        #expect(revBefore != nil)
        try await client.delete(id: rec.id)
        #expect(try await client.items().isEmpty)
        #expect(try await client.info().rev != revBefore)
    }

    /// The Dock must learn about changes from Bonjour alone: browsing sees the new revision, and nothing
    /// connects to the TV (which is what would wake a sleeping one).
    @MainActor
    @Test(.timeLimit(.minutes(1))) func revisionIsAdvertisedAndBrowsingNeverConnects() async throws {
        let root = tempDir()
        let library = MediaLibrary(root: root, index: FileIndexStore(url: root.appendingPathComponent("i.json")))
        let rec = MediaItem(kind: .recording, title: "News", fileExtension: "ts", status: .complete)
        await library.upsert(rec)
        try Data("x".utf8).write(to: library.fileURL(for: rec))

        let pairing = PairingManager(defaults: nil, pin: "135790")
        let server = ShareServer(dataSource: TestDataSource(library: library), pairing: pairing)
        let name = "Rev TV \(UUID().uuidString.prefix(6))"
        server.start(port: 0, name: name, idleTimeout: nil)
        defer { server.stop() }

        let browser = ShareBrowser()
        browser.start()
        defer { browser.stop() }
        func advertised() -> String? { browser.services.first { $0.name == name }?.revision }
        func wait(until done: () -> Bool) async throws {
            for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(100)) }
        }

        try await wait { advertised() != nil }
        let first = try #require(advertised())
        #expect(browser.knownEndpoint(for: name) == nil, "browsing must not resolve (connect to) the TV")

        // A change on the TV (here: the recording is removed) shows up as a new revision.
        await library.delete(id: rec.id)
        server.refreshRevision()
        try await wait { advertised() != first }
        #expect(advertised() != first)
        #expect(browser.knownEndpoint(for: name) == nil)

        // Asking for the endpoint is the one step that connects.
        let endpoint = try #require(await browser.endpoint(for: name))
        #expect(try await ShareClient(baseURL: endpoint.baseURL).info().rev == advertised())
    }
}

@Suite("Share revision")
struct ShareRevisionTests {
    private func job(_ id: String, start: TimeInterval = 1_000) -> ShareAPI.ScheduleJob {
        ShareAPI.ScheduleJob(id: id, channelName: "One", title: "Show", description: nil,
                             streamURL: URL(string: "http://p.example/live/1.ts")!, userAgent: "UA",
                             start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: start + 600))
    }

    @Test func changesOnlyWhenWhatTheDockUsesChanges() {
        var a = MediaItem(kind: .recording, title: "A", fileExtension: "ts", status: .inProgress)
        var b = MediaItem(kind: .download, title: "B", fileExtension: "mp4", status: .complete)
        let base = ShareAPI.revision(items: [a, b], jobs: [job("j1")])

        #expect(ShareAPI.revision(items: [b, a], jobs: [job("j1")]) == base, "order doesn't matter")
        b.title = "Renamed"; b.fileSize = 99; b.copiedToMac = true
        #expect(ShareAPI.revision(items: [a, b], jobs: [job("j1")]) == base, "details the Dock doesn't act on")

        a.status = .complete
        #expect(ShareAPI.revision(items: [a, b], jobs: [job("j1")]) != base, "a recording finished")
        #expect(ShareAPI.revision(items: [b], jobs: [job("j1")]) != base, "an item went")
        #expect(ShareAPI.revision(items: [a, b], jobs: []) != base, "a job was accepted")
        #expect(ShareAPI.revision(items: [a, b], jobs: [job("j1", start: 2_000)]) != base, "a job moved")
        #expect(base.count == 12)
    }
}

@Suite("Share to Mac over HTTPS")
struct ShareTLSTests {
    @Test func certificateIsValidDER() throws {
        var error: Unmanaged<CFError>?
        let key = try #require(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                                                       kSecAttrKeySizeInBits: 256] as CFDictionary, &error))
        let der = try SelfSignedCertificate.make(privateKey: key, commonName: "TSE-S IPTV")
        let cert = try #require(SecCertificateCreateWithData(nil, der as CFData))
        #expect(SecCertificateCopySubjectSummary(cert) as String? == "TSE-S IPTV")
        #expect(DER.oid("1.2.840.10045.4.3.2") == Data([0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]))
        #expect(ShareTLS.shortFingerprint("abcdef0123456789ff") == "AB:CD:EF:01:23:45:67:89")
    }

    @Test(.timeLimit(.minutes(1))) func pairPinDownloadAndRefuseOtherCertificate() async throws {
        let label = "tse-s-tests-\(UUID().uuidString)"
        defer { KeychainTestLock.lock.withLock { ShareIdentity.delete(label: label) } }
        let (identity, again) = try KeychainTestLock.lock.withLock {
            let made = try ShareIdentity.loadOrCreate(label: label, commonName: "TSE-S IPTV test")
            return (made, try ShareIdentity.loadOrCreate(label: label, commonName: "TSE-S IPTV test"))
        }
        // Loading again finds the same certificate rather than making a new one.
        #expect(again.fingerprint == identity.fingerprint)

        let root = tempDir()
        let library = MediaLibrary(root: root, index: FileIndexStore(url: root.appendingPathComponent("i.json")))
        var rec = MediaItem(kind: .recording, title: "Secure Show", fileExtension: "ts", status: .complete)
        let payload = Data((0..<200_000).map { UInt8($0 % 249) })
        rec.fileSize = Int64(payload.count)
        await library.upsert(rec)
        try payload.write(to: library.fileURL(for: rec))

        let server = ShareServer(dataSource: TestDataSource(library: library), pairing: PairingManager(defaults: nil, pin: "135790"))
        let ports = AsyncStream<UInt16>.makeStream()
        server.onStateChange = { state in
            if case .running(let port) = state { ports.continuation.yield(port); ports.continuation.finish() }
            if case .failed = state { ports.continuation.finish() }
        }
        server.start(port: 0, name: "TLS TV \(UUID().uuidString.prefix(4))", idleTimeout: nil, tls: identity.serverOptions())
        var port: UInt16 = 0
        for await p in ports.stream { port = p }
        try #require(port != 0, "server failed to start")
        defer { server.stop() }
        let base = URL(string: "https://127.0.0.1:\(port)")!

        // Pairing: nothing pinned yet, the client records the certificate it was shown.
        var pairing = ShareClient(baseURL: base)
        pairing.token = try await pairing.pair(pin: "135790", deviceName: "Mac")
        #expect(pairing.serverFingerprint == identity.fingerprint)

        // Afterwards: pinned client and download.
        let client = ShareClient(baseURL: base, token: pairing.token, pinnedFingerprint: identity.fingerprint)
        #expect(try await client.items().map(\.title) == ["Secure Show"])
        let dest = tempDir().appendingPathComponent("secure.ts")
        let saved = try await ResumableDownload(request: client.fileRequest(id: rec.id), destination: dest,
                                                pinnedFingerprint: identity.fingerprint).run()
        #expect(try Data(contentsOf: saved) == payload)

        // A server with another certificate is refused before the token is sent.
        let impostor = ShareClient(baseURL: base, token: pairing.token, pinnedFingerprint: String(repeating: "0", count: 64))
        await #expect(throws: ShareClientError.certificateChanged) { try await impostor.items() }
        let badDest = tempDir().appendingPathComponent("bad.ts")
        await #expect(throws: (any Error).self) {
            try await ResumableDownload(request: impostor.fileRequest(id: rec.id), destination: badDest,
                                        pinnedFingerprint: String(repeating: "0", count: 64)).run()
        }
    }
}
