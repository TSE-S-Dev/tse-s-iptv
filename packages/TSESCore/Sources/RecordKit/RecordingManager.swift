import Foundation
import Observation
import XtreamKit

/// Optional post-processing to turn a `.ts` recording into `.mp4` without re-encoding.
/// FFmpeg (via MPVKit) provides it; without it, recordings stay `.ts`.
public protocol Remuxer: Sendable {
    func remux(_ input: URL, to output: URL) async throws
}

/// Starts and stops recordings, runs the schedule while the app is open, and writes JSON sidecars.
///
/// tvOS suspends apps that are not on screen, so a scheduled recording on the Apple TV only runs if
/// TSE-S IPTV is open at that time. For unattended recording, the schedule is handed to TSE-S Dock.
@MainActor
@Observable
public final class RecordingManager {
    public struct Active: Identifiable, Sendable {
        public var id: String { itemID }
        public var itemID: String
        public var streamID: Int
        public var title: String
        public var bytes: Int64
        public var reconnecting: Bool
        public var scheduleID: String?
    }

    public private(set) var active: [String: Active] = [:]
    public private(set) var schedule: [ScheduledRecording] = []
    public var settings: RecordingSettings { didSet { settings.save(to: defaults) } }
    public var isRecording: Bool { !active.isEmpty }
    /// Called with user-facing warnings (e.g. connection limit).
    public var onWarning: ((String) -> Void)?

    public let library: MediaLibrary
    private let defaults: UserDefaults
    private var recorders: [String: StreamRecorder] = [:]
    private var timer: Timer?
    private let remuxer: Remuxer?

    /// Set once at launch by a module that can remux (the FFmpeg engine), before any manager is created.
    public static var defaultRemuxer: Remuxer?
    /// True when finished recordings can be turned into MP4.
    public static var canRemuxToMP4: Bool { defaultRemuxer != nil }

    public init(library: MediaLibrary, defaults: UserDefaults = .standard, remuxer: Remuxer? = nil) {
        self.library = library
        self.defaults = defaults
        self.remuxer = remuxer ?? Self.defaultRemuxer
        settings = RecordingSettings.load(from: defaults)
        if let data = defaults.data(forKey: "tse-s-iptv.schedule"),
           let saved = try? JSONDecoder().decode([ScheduledRecording].self, from: data) {
            schedule = saved
        }
    }

    // MARK: Instant recording

    /// Starts recording a channel now. `until` defaults to the end of the current programme plus padding,
    /// or 2 hours if there is no guide.
    @discardableResult
    public func startRecording(client: XtreamClient, stream: LiveStream, programme: EPGProgramme?,
                               until: Date? = nil, scheduleID: String? = nil,
                               checkConnections: Bool = true) async throws -> MediaItem {
        if let existing = active.values.first(where: { $0.streamID == stream.id }) {
            if let item = await library.item(id: existing.itemID) { return item }
        }
        // Respect max_connections: the recorder opens its own connection. When the user is also watching,
        // that playback already counts in `active_cons`, so one more is always needed. The player skips this
        // check when it hands its own connection to the recorder (see PlayerController.record()).
        do {
            if checkConnections { try await client.ensureConnectionsAvailable(additional: 1) }
        } catch let error as XtreamError {
            if case .connectionLimitReached = error { throw error }  // callers explain it in context
            // Couldn't check (e.g. the panel didn't answer): try anyway.
        }

        let end = until ?? programme.map { $0.end.addingTimeInterval(TimeInterval(settings.paddingAfterMinutes * 60)) }
            ?? Date().addingTimeInterval(2 * 3600)
        var item = MediaItem(kind: .recording, title: programme?.title ?? stream.name, fileExtension: "ts", status: .inProgress)
        item.channelName = stream.name
        item.programmeDescription = programme?.description
        item.artworkURL = stream.iconURL
        item.source = .init(kind: .live, id: stream.id)
        await library.upsert(item)

        let url = client.urls.live(streamID: stream.id, format: .ts)
        let itemID = item.id
        let recorder = StreamRecorder(url: url, fileURL: library.fileURL(for: item), endDate: end,
                                      headers: client.streamHeaders) { [weak self] event in
            Task { @MainActor in self?.handle(event, itemID: itemID) }
        }
        recorders[item.id] = recorder
        active[item.id] = Active(itemID: item.id, streamID: stream.id, title: item.title, bytes: 0, reconnecting: false, scheduleID: scheduleID)
        recorder.start()
        return item
    }

    public func stopRecording(itemID: String) {
        recorders[itemID]?.stop()
    }

    public func isRecording(streamID: Int) -> Bool { active.values.contains { $0.streamID == streamID } }

    private func handle(_ event: StreamRecorder.Event, itemID: String) {
        switch event {
        case .started:
            break
        case .progress(let bytes):
            active[itemID]?.bytes = bytes
            active[itemID]?.reconnecting = false
        case .reconnecting:
            active[itemID]?.reconnecting = true
        case .gap(let gap):
            Task { await library.update(id: itemID) { $0.gaps.append(gap) } }
        case .finished(let bytes):
            finish(itemID: itemID, bytes: bytes, error: nil)
        case .failed(let message):
            finish(itemID: itemID, bytes: recorders[itemID]?.bytesWritten ?? 0, error: message)
        }
    }

    private func finish(itemID: String, bytes: Int64, error: String?) {
        let scheduleID = active[itemID]?.scheduleID
        recorders[itemID] = nil
        active[itemID] = nil
        if let scheduleID, let i = schedule.firstIndex(where: { $0.id == scheduleID }) {
            schedule[i].state = error == nil || bytes > 0 ? .done : .failed
            persistSchedule()
        }
        let format = settings.fileFormat
        let remuxer = self.remuxer
        let library = self.library
        Task {
            await library.update(id: itemID) {
                $0.fileSize = bytes
                $0.completedAt = Date()
                $0.status = bytes > 0 ? .complete : .failed
                $0.errorMessage = error
            }
            if let item = await library.item(id: itemID) {
                let lost = item.gaps.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }
                let duration = max(0, (item.completedAt ?? Date()).timeIntervalSince(item.createdAt) - lost)
                await library.update(id: itemID) { $0.duration = duration }
                if format == .mp4, let remuxer, bytes > 0 {
                    let input = library.fileURL(for: item)
                    var mp4 = item
                    mp4.fileName = "\(item.id).mp4"
                    let output = library.fileURL(for: mp4)
                    if (try? await remuxer.remux(input, to: output)) != nil {
                        try? FileManager.default.removeItem(at: input)
                        let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int64) ?? bytes
                        let mp4Name = mp4.fileName
                        await library.update(id: itemID) { $0.fileName = mp4Name; $0.fileSize = size }
                    }
                }
                Self.writeSidecar(for: await library.item(id: itemID) ?? item, library: library)
            }
        }
    }

    /// Small JSON next to the file: channel, programme title, EPG description and artwork.
    nonisolated static func writeSidecar(for item: MediaItem, library: MediaLibrary) {
        let url = library.fileURL(for: item).deletingPathExtension().appendingPathExtension("json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(item) { try? data.write(to: url, options: .atomic) }
    }

    // MARK: Scheduled recording

    public func schedule(stream: LiveStream, programme: EPGProgramme) -> ScheduledRecording {
        let s = ScheduledRecording(streamID: stream.id, channelName: stream.name, title: programme.title,
                                   programmeDescription: programme.description, artworkURL: stream.iconURL,
                                   start: programme.start, end: programme.end,
                                   paddingBefore: TimeInterval(settings.paddingBeforeMinutes * 60),
                                   paddingAfter: TimeInterval(settings.paddingAfterMinutes * 60))
        schedule.append(s)
        schedule.sort { $0.start < $1.start }
        persistSchedule()
        return s
    }

    public func cancel(scheduleID: String) {
        guard let i = schedule.firstIndex(where: { $0.id == scheduleID }) else { return }
        if let itemID = active.values.first(where: { $0.scheduleID == scheduleID })?.itemID { stopRecording(itemID: itemID) }
        schedule[i].state = .cancelled
        persistSchedule()
    }

    public func removeFinishedSchedules() {
        schedule.removeAll { [.done, .failed, .cancelled].contains($0.state) }
        persistSchedule()
    }

    /// Marks schedules as handed to TSE-S Dock so the Apple TV doesn't also record them.
    public func markHandedToMac(ids: [String]) {
        for i in schedule.indices where ids.contains(schedule[i].id) && schedule[i].state == .scheduled {
            schedule[i].state = .handedToMac
        }
        persistSchedule()
    }

    public var upcoming: [ScheduledRecording] { schedule.filter { $0.state == .scheduled || $0.state == .handedToMac } }

    /// Checks the schedule every 15 seconds while the app is open and starts what is due.
    public func startScheduler(client: @escaping @MainActor () -> XtreamClient?, streamLookup: @escaping @MainActor (Int) -> LiveStream?,
                               isWatching: @escaping @MainActor () -> Bool) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick(client: client(), streamLookup: streamLookup, watching: isWatching())
            }
        }
        tick(client: client(), streamLookup: streamLookup, watching: isWatching())
    }

    public func stopScheduler() { timer?.invalidate(); timer = nil }

    private func tick(client: XtreamClient?, streamLookup: (Int) -> LiveStream?, watching: Bool, now: Date = Date()) {
        guard let client else { return }
        for (i, s) in schedule.enumerated() {
            if s.state == .scheduled && s.effectiveEnd <= now {
                schedule[i].state = .failed  // missed while the app was closed
                persistSchedule()
                continue
            }
            guard s.shouldBeRecording(at: now) else { continue }
            schedule[i].state = .recording
            persistSchedule()
            let stream = streamLookup(s.streamID) ?? LiveStream(id: s.streamID, name: s.channelName)
            let programme = EPGProgramme(channelID: "", title: s.title, description: s.programmeDescription, start: s.start, end: s.end)
            let scheduleID = s.id
            Task {
                do {
                    let item = try await startRecording(client: client, stream: stream, programme: programme,
                                                        until: s.effectiveEnd, scheduleID: scheduleID)
                    if let j = schedule.firstIndex(where: { $0.id == scheduleID }) { schedule[j].mediaItemID = item.id }
                } catch {
                    if let j = schedule.firstIndex(where: { $0.id == scheduleID }) { schedule[j].state = .failed }
                    onWarning?("Scheduled recording of \(s.title) could not start: \(error.localizedDescription)")
                }
                persistSchedule()
            }
        }
    }

    private func persistSchedule() {
        if let data = try? JSONEncoder().encode(schedule) { defaults.set(data, forKey: "tse-s-iptv.schedule") }
    }
}
