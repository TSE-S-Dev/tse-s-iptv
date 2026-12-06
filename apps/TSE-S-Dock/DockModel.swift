import AppKit
import Foundation
import MediaRemux
import Observation
import RecordKit
import ServiceManagement
import ShareKit
import XtreamKit

/// TSE-S Dock: finds Apple TVs running TSE-S IPTV, pulls new recordings and downloads to a folder,
/// and records the Apple TV's scheduled programmes in the background.
///
/// It never polls. A TV advertises a share revision in its Bonjour TXT record, which the network answers
/// even while the TV sleeps; the Dock connects to a TV (waking it) only when that revision differs from the
/// last one it finished syncing, when you press "Check now", or when you pair.
@MainActor
@Observable
final class DockModel {
    struct Transfer: Identifiable {
        enum State { case queued, running, done, failed(String) }
        let id: String
        let tv: String
        let title: String
        var received: Int64 = 0
        var total: Int64?
        var state: State = .queued
        var fraction: Double? { total.flatMap { $0 > 0 ? Double(received) / Double($0) : nil } }
    }

    struct LocalRecording: Identifiable {
        let id: String
        let job: ShareAPI.ScheduleJob
        var state: String
    }

    let browser = ShareBrowser()
    private(set) var transfers: [Transfer] = []
    private(set) var recordings: [LocalRecording] = []
    private(set) var lastSync: Date?
    private(set) var lastError: String?
    private(set) var isSyncing = false

    var autoPull: Bool { didSet { defaults.set(autoPull, forKey: "dock.autoPull") } }
    var backgroundRecorder: Bool { didSet { defaults.set(backgroundRecorder, forKey: "dock.backgroundRecorder") } }
    /// MP4 (the default) plays in QuickTime and everywhere else on the Mac; .ts keeps the broadcast as is.
    var fileFormat: RecordingFileFormat { didSet { defaults.set(fileFormat.rawValue, forKey: "dock.fileFormat") } }
    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { lastError = "Couldn't change Launch at Login: \(error.localizedDescription)" }
        }
    }
    private(set) var folder: URL

    private let defaults = UserDefaults.standard
    private let vault = CredentialVault(service: "cloud.thesoftwareengineer.tse-s-iptv.dock.tokens")
    /// TV name → Keychain item ID for its token.
    private var pairedIDs: [String: UUID]
    private var pulled: Set<String>
    /// TV name → its HTTPS certificate fingerprint, recorded when pairing and required from then on.
    private var fingerprints: [String: String]
    /// TV name → the revision whose changes have all been handled.
    private var syncedRevisions: [String: String]
    /// TV name → failed attempts at the current revision, and the pending retry.
    private var retries: [String: (revision: String, attempts: Int, timer: Timer?)] = [:]
    static let retryDelay: TimeInterval = 5 * 60
    static let maxAttempts = 3
    private var recorders: [String: StreamRecorder] = [:]
    private var recordingTimers: [String: Timer] = [:]

    init() {
        autoPull = defaults.object(forKey: "dock.autoPull") as? Bool ?? true
        backgroundRecorder = defaults.object(forKey: "dock.backgroundRecorder") as? Bool ?? true
        fileFormat = defaults.string(forKey: "dock.fileFormat").flatMap(RecordingFileFormat.init(rawValue:)) ?? .mp4
        pairedIDs = (defaults.dictionary(forKey: "dock.paired") as? [String: String] ?? [:]).compactMapValues(UUID.init(uuidString:))
        pulled = Set(defaults.stringArray(forKey: "dock.pulled") ?? [])
        fingerprints = defaults.dictionary(forKey: "dock.fingerprints") as? [String: String] ?? [:]
        syncedRevisions = defaults.dictionary(forKey: "dock.revisions") as? [String: String] ?? [:]
        folder = Self.restoreFolder() ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TSE-S IPTV", isDirectory: true)
    }

    func start() {
        browser.onChange = { [weak self] in self?.syncChangedTVs() }
        browser.start()
    }

    func isPaired(_ name: String) -> Bool { pairedIDs[name].flatMap { vault.password(for: $0) } != nil }

    /// A paired TV whose build doesn't advertise a revision: it's only checked with "Check now".
    func needsTVUpdate(_ tv: ShareService) -> Bool { isPaired(tv.name) && tv.revision == nil }

    // MARK: Pairing

    /// Asks the Apple TV to put its PIN on screen. Older TV builds don't know this request: the PIN is
    /// then in Settings › Share to Mac on the TV.
    func showPIN(on name: String) async {
        guard let tv = await browser.endpoint(for: name) else { return }
        try? await ShareClient(baseURL: tv.baseURL).showPIN(deviceName: Host.current().localizedName ?? "Mac")
    }

    func pair(_ name: String, pin: String) async throws {
        guard let tv = await browser.endpoint(for: name) else {
            throw ShareClientError.http(0, "Couldn't reach \(name). Is Share to Mac still on?")
        }
        // Nothing pinned yet: the client accepts the TV's certificate and records its fingerprint.
        let client = ShareClient(baseURL: tv.baseURL)
        let token = try await client.pair(pin: pin, deviceName: Host.current().localizedName ?? "Mac")
        let id = pairedIDs[tv.name] ?? UUID()
        try vault.setPassword(token, for: id)
        pairedIDs[tv.name] = id
        fingerprints[tv.name] = tv.secure ? client.serverFingerprint : nil
        persistPaired()
        await sync(name)
    }

    func unpair(_ name: String) {
        if let id = pairedIDs.removeValue(forKey: name) { vault.removePassword(for: id) }
        fingerprints[name] = nil
        syncedRevisions[name] = nil
        cancelRetry(name)
        persistPaired()
    }

    /// Short form of the pinned certificate, to compare with Settings › Share to Mac on the TV.
    func certificate(of name: String) -> String? { fingerprints[name].map(ShareTLS.shortFingerprint) }

    private func client(for tv: ShareEndpoint) throws -> ShareClient? {
        guard let id = pairedIDs[tv.name], let token = vault.password(for: id) else { return nil }
        // Paired over HTTPS but now offered plain HTTP: don't send the token unencrypted.
        if !tv.secure && fingerprints[tv.name] != nil { throw ShareClientError.insecure }
        return ShareClient(baseURL: tv.baseURL, token: token, pinnedFingerprint: tv.secure ? fingerprints[tv.name] : nil)
    }

    /// A TV paired over HTTP that has since turned HTTPS on: keep the certificate seen on first use.
    private func rememberCertificate(of tv: ShareEndpoint, from client: ShareClient) {
        guard tv.secure, fingerprints[tv.name] == nil, let fp = client.serverFingerprint else { return }
        fingerprints[tv.name] = fp
        persistPaired()
    }

    // MARK: Sync

    /// Syncs each paired TV whose advertised revision differs from the last one handled. Reading the
    /// revision doesn't touch the TV; only a TV with something new is contacted.
    private func syncChangedTVs() {
        for tv in browser.services where isPaired(tv.name) {
            guard let rev = tv.revision, rev != syncedRevisions[tv.name] else { continue }
            if let r = retries[tv.name], r.revision == rev { continue }  // a retry is already pending
            Task { await sync(tv.name) }
        }
    }

    /// "Check now": every paired TV, whatever its revision. This wakes sleeping TVs, which is what the
    /// button is for.
    func sync() async {
        for tv in browser.services where isPaired(tv.name) { await sync(tv.name) }
    }

    private var syncing: Set<String> = []

    func sync(_ name: String) async {
        guard !syncing.contains(name) else { return }
        syncing.insert(name)
        isSyncing = true
        defer {
            syncing.remove(name)
            isSyncing = !syncing.isEmpty
            lastSync = Date()
        }
        lastError = nil
        do {
            guard let tv = await browser.endpoint(for: name), let client = try client(for: tv) else { return }
            // The revision at the start: anything that changes during this sync (including our own copies
            // and accepted jobs) gives a new revision, and so one more quick sync while the TV is awake.
            let info = try await client.info()
            rememberCertificate(of: tv, from: client)
            var complete = true
            if autoPull { complete = try await pull(from: tv, client: client) }
            if backgroundRecorder { try await takeSchedule(from: tv, client: client) }
            if complete { finished(name, revision: info.rev) } else { failed(name) }
        } catch ShareClientError.notPaired {
            unpair(name)
            lastError = "\(name) forgot this Mac. Pair again with the PIN."
        } catch let error as ShareClientError where error == .certificateChanged || error == .insecure {
            unpair(name)
            lastError = "\(name): \(error.localizedDescription)"
        } catch {
            browser.forget(name)  // the address may have changed
            lastError = "\(name): \(error.localizedDescription)"
            failed(name)
        }
    }

    private func finished(_ name: String, revision: String?) {
        cancelRetry(name)
        guard let revision else { return }
        syncedRevisions[name] = revision
        defaults.set(syncedRevisions, forKey: "dock.revisions")
    }

    /// Tries the same revision again a few times, minutes apart, rather than every minute.
    private func failed(_ name: String) {
        guard let rev = browser.services.first(where: { $0.name == name })?.revision else { return }
        var entry = retries[name].flatMap { $0.revision == rev ? $0 : nil } ?? (revision: rev, attempts: 0, timer: nil)
        entry.timer?.invalidate()
        entry.attempts += 1
        entry.timer = nil
        if entry.attempts < Self.maxAttempts {
            entry.timer = Timer.scheduledTimer(withTimeInterval: Self.retryDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { _ = Task { await self?.sync(name) } }
            }
        }
        retries[name] = entry
    }

    private func cancelRetry(_ name: String) {
        retries.removeValue(forKey: name)?.timer?.invalidate()
    }

    /// Auto-pull: copy every new recording and download, then tell the Apple TV it can free the space.
    /// Returns false if any copy failed, so the sync is tried again.
    private func pull(from tv: ShareEndpoint, client: ShareClient) async throws -> Bool {
        let items = try await client.items().filter { $0.status == "complete" && !pulled.contains("\(tv.name)|\($0.id)") }
        guard !items.isEmpty else { return true }
        var allCopied = true
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for item in items {
            let key = "\(tv.name)|\(item.id)"
            transfers.insert(Transfer(id: key, tv: tv.name, title: item.title, total: item.size), at: 0)
            update(key) { $0.state = .running }
            let dest = folder.appendingPathComponent(item.fileName)
            do {
                let download = ResumableDownload(request: client.fileRequest(id: item.id), destination: dest,
                                                 pinnedFingerprint: client.pinning?.pinned ?? client.serverFingerprint) { [weak self] received, total in
                    Task { @MainActor in self?.update(key) { $0.received = received; if let total { $0.total = total } } }
                }
                _ = try await download.run()
                var copied = item
                if fileFormat == .mp4, dest.pathExtension.lowercased() == "ts" {
                    let final = await convertToMP4(dest)
                    copied.fileName = final.lastPathComponent
                }
                try? writeSidecar(copied, next: folder.appendingPathComponent(copied.fileName))
                try await client.markCopied(id: item.id)
                pulled.insert(key)
                defaults.set(Array(pulled), forKey: "dock.pulled")
                update(key) { $0.state = .done }
            } catch {
                update(key) { $0.state = .failed(error.localizedDescription) }
                allCopied = false
            }
        }
        transfers = Array(transfers.prefix(30))
        return allCopied
    }

    private func writeSidecar(_ item: ShareAPI.Item, next file: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(item).write(to: file.deletingPathExtension().appendingPathExtension("json"), options: .atomic)
    }

    private func update(_ id: String, _ change: (inout Transfer) -> Void) {
        if let i = transfers.firstIndex(where: { $0.id == id }) { change(&transfers[i]) }
    }

    // MARK: Background recorder

    /// Accepts the Apple TV's scheduled recordings and records them here, even while the TV sleeps.
    private func takeSchedule(from tv: ShareEndpoint, client: ShareClient) async throws {
        let jobs = try await client.schedule().filter { job in job.end > Date() && !recordings.contains { $0.id == job.id } }
        guard !jobs.isEmpty else { return }
        try await client.accept(jobIDs: jobs.map(\.id))
        for job in jobs {
            recordings.append(LocalRecording(id: job.id, job: job, state: "Scheduled for \(job.start.formatted(date: .abbreviated, time: .shortened))"))
            let delay = max(0, job.start.timeIntervalSinceNow)
            recordingTimers[job.id] = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.startRecording(job) }
            }
        }
    }

    private func startRecording(_ job: ShareAPI.ScheduleJob) {
        let dir = folder.appendingPathComponent("Recordings", isDirectory: true)
        let accessing = folder.startAccessingSecurityScopedResource()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var item = MediaItem(kind: .recording, title: job.title, fileExtension: "ts", status: .inProgress)
        item.channelName = job.channelName
        item.programmeDescription = job.description
        item.createdAt = Date()
        let file = dir.appendingPathComponent(item.suggestedFileName)
        let id = job.id
        let recorder = StreamRecorder(url: job.streamURL, fileURL: file, endDate: job.end, headers: ["User-Agent": job.userAgent]) { [weak self] event in
            Task { @MainActor in
                guard let self, let i = self.recordings.firstIndex(where: { $0.id == id }) else { return }
                switch event {
                case .started: self.recordings[i].state = "Recording"
                case .progress(let b): self.recordings[i].state = "Recording · \(ByteCountFormatter.string(fromByteCount: b, countStyle: .file))"
                case .reconnecting: self.recordings[i].state = "Reconnecting…"
                case .gap: break
                case .finished(let b):
                    self.recorders[id] = nil
                    guard self.fileFormat == .mp4, b > 0 else {
                        self.recordings[i].state = "Done · \(ByteCountFormatter.string(fromByteCount: b, countStyle: .file))"
                        if accessing { self.folder.stopAccessingSecurityScopedResource() }
                        return
                    }
                    self.recordings[i].state = "Converting to MP4…"
                    Task {
                        let final = await self.convertToMP4(file)
                        let size = (try? FileManager.default.attributesOfItem(atPath: final.path)[.size] as? Int64) ?? b
                        if let j = self.recordings.firstIndex(where: { $0.id == id }) {
                            self.recordings[j].state = "Done · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
                        }
                        if accessing { self.folder.stopAccessingSecurityScopedResource() }
                    }
                case .failed(let m):
                    self.recordings[i].state = "Failed: \(m)"
                    self.recorders[id] = nil
                }
            }
        }
        recorders[id] = recorder
        recorder.start()
    }

    /// Copies a .ts into an .mp4 next to it (no re-encoding) and deletes the .ts. Returns the file to keep:
    /// the .ts itself if the conversion fails.
    private func convertToMP4(_ ts: URL) async -> URL {
        var output = ts.deletingPathExtension().appendingPathExtension("mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: output.path) {
            output = ts.deletingLastPathComponent()
                .appendingPathComponent("\(ts.deletingPathExtension().lastPathComponent) \(n).mp4")
            n += 1
        }
        do {
            try await FFRemuxer().remux(ts, to: output)
            try? FileManager.default.removeItem(at: ts)
            return output
        } catch {
            lastError = "Couldn't convert \(ts.lastPathComponent) to MP4, so it was kept as .ts: \(error.localizedDescription)"
            return ts
        }
    }

    func cancelRecording(_ id: String) {
        recordingTimers.removeValue(forKey: id)?.invalidate()
        recorders.removeValue(forKey: id)?.stop()
        recordings.removeAll { $0.id == id }
    }

    // MARK: Folder

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.directoryURL = folder
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        if let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(bookmark, forKey: "dock.folderBookmark")
        }
    }

    func revealFolder() { NSWorkspace.shared.activateFileViewerSelecting([folder]) }

    private static func restoreFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: "dock.folderBookmark") else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    private func persistPaired() {
        defaults.set(pairedIDs.mapValues(\.uuidString), forKey: "dock.paired")
        defaults.set(fingerprints, forKey: "dock.fingerprints")
    }
}
