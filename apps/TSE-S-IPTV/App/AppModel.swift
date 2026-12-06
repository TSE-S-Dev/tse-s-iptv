import CatalogStore
import Foundation
import Observation
import PlayerKit
import RecordKit
import SwiftData
#if os(tvOS)
import TVServices
#else
import WidgetKit
#endif
import UIKit
import XtreamKit

/// What the player is asked to play.
struct PlaybackRequest: Identifiable {
    enum Content {
        /// A live channel, with the list it was chosen from for zapping.
        case live(LiveStream, list: [LiveStream])
        case catchUp(LiveStream, EPGProgramme)
        case film(VODStream)
        case episode(Episode, seriesID: Int, seriesName: String, artwork: URL?)
        case local(MediaItem)
    }
    let id = UUID()
    var content: Content
    /// Start recording as soon as the channel plays (sharing the connection if it's the only one).
    var recordOnStart = false
}

/// App-wide state: the signed-in profile, its API client, the catalogue, and the recording,
/// download and sharing services.
@MainActor
@Observable
final class AppModel {
    let profiles: ProfileStore
    let container: ModelContainer
    let sync: CatalogSync
    let library: MediaLibrary
    let recordings: RecordingManager
    let downloads: DownloadManager
    let share: ShareController
    let parental: ParentalControls
    let tips = TipJar()

    private(set) var client: XtreamClient?
    private(set) var userInfo: UserInfo?
    private(set) var isRefreshing = false
    /// Bumped after every catalogue refresh so list views reload.
    private(set) var catalogVersion = 0
    var toast: String?
    var nowPlaying: PlaybackRequest?
    var isPlaying: Bool { nowPlaying != nil }

    var playerSettings: PlayerSettings { didSet { playerSettings.save(to: AppConfig.defaults) } }
    var interface: InterfaceSettings { didSet { AppConfig.defaults.encode(interface, forKey: "tse-s-iptv.interface") } }
    var network: NetworkSettings { didSet { AppConfig.defaults.encode(network, forKey: "tse-s-iptv.network") } }
    var hasSeenWelcome: Bool { didSet { AppConfig.defaults.set(hasSeenWelcome, forKey: "tse-s-iptv.welcomeSeen") } }

    init() {
        let defaults = AppConfig.defaults
        profiles = ProfileStore(defaults: defaults)
        do {
            container = try CatalogSchema.makeContainer(appGroup: AppConfig.appGroup)
        } catch {
            // A corrupt cache is not worth crashing for: everything in it can be downloaded again.
            try? FileManager.default.removeItem(at: CatalogSchema.storeDirectory(appGroup: AppConfig.appGroup))
            container = (try? CatalogSchema.makeContainer(appGroup: AppConfig.appGroup)) ?? (try! CatalogSchema.makeContainer(inMemory: true))
        }
        sync = CatalogSync(modelContainer: container)
        library = MediaLibrary.makeDefault(defaults: defaults)
        recordings = RecordingManager(library: library, defaults: defaults)
        downloads = DownloadManager(library: library, maxConcurrent: RecordingSettings.load(from: defaults).simultaneousDownloads, defaults: defaults)
        share = ShareController(library: library, recordings: recordings)
        parental = ParentalControls(defaults: defaults)
        tips.start()
        playerSettings = PlayerSettings.load(from: defaults)
        interface = defaults.decoded(InterfaceSettings.self, forKey: "tse-s-iptv.interface") ?? InterfaceSettings()
        network = defaults.decoded(NetworkSettings.self, forKey: "tse-s-iptv.network") ?? NetworkSettings()
        hasSeenWelcome = defaults.bool(forKey: "tse-s-iptv.welcomeSeen")

        recordings.onWarning = { [weak self] message in self?.toast = message }
        share.clientProvider = { [weak self] in self?.client }
        share.userAgent = { [weak self] in self?.network.userAgent ?? XtreamClient.defaultUserAgent }
    }

    var profileID: UUID? { profiles.activeProfile?.id }

    func catalog() -> CatalogLibrary? {
        profileID.map { CatalogLibrary(context: container.mainContext, profileID: $0) }
    }

    // MARK: Sign-in

    /// Signs in to a new provider, saves it as a profile and makes it active.
    func signIn(name: String, credentials: XtreamCredentials) async throws {
        let client = XtreamClient(credentials: credentials, userAgent: network.userAgent, timeout: TimeInterval(network.timeoutSeconds))
        let login = try await client.login()
        try profiles.add(name: name, credentials: credentials, userAgent: network.userAgent)
        self.client = client
        userInfo = login.userInfo
        hasSeenWelcome = true
        await refresh(force: true)
    }

    /// Connects to the active profile on launch or after switching.
    func connect() async {
        guard let profile = profiles.activeProfile, let creds = profiles.credentials(for: profile) else { client = nil; return }
        let client = XtreamClient(credentials: creds, userAgent: profile.userAgent ?? network.userAgent,
                                  timeout: TimeInterval(network.timeoutSeconds))
        self.client = client
        startScheduler()
        do {
            userInfo = try await client.login().userInfo
        } catch {
            toast = error.localizedDescription
        }
        await refresh(force: false)
    }

    func switchProfile(_ profile: Profile) async {
        profiles.activeProfileID = profile.id
        userInfo = nil
        catalogVersion += 1
        await connect()
    }

    /// Signs out of the active provider: stops playback, cancels recordings scheduled on it, and removes
    /// its password and cached lists. Another profile takes over if there is one; otherwise the welcome
    /// screen returns. Recordings already saved stay in the Library.
    func signOut() async {
        guard let profile = profiles.activeProfile else { return }
        nowPlaying = nil
        #if RECORDING_ENABLED
        for job in recordings.upcoming where job.state == .scheduled { recordings.cancel(scheduleID: job.id) }
        #endif
        await removeProfile(profile)
        toast = "Signed out of \(profile.name)"
    }

    func removeProfile(_ profile: Profile) async {
        try? await sync.removeProfile(profile.id)
        profiles.remove(profile)
        catalogVersion += 1
        if profiles.activeProfile != nil { await connect() } else { client = nil; userInfo = nil }
    }

    // MARK: Catalogue

    /// Refreshes the cached lists in the background when older than the refresh interval, or now when forced.
    func refresh(force: Bool) async {
        guard let client, let profileID, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let done = try await sync.refreshIfNeeded(client: client, profileID: profileID, force: force,
                                                     maxAge: TimeInterval(network.refreshIntervalHours * 3600))
            if !done.isEmpty { catalogVersion += 1 }
            if force { toast = "Playlist refreshed" }
        } catch {
            toast = "Couldn't refresh the playlist: \(error.localizedDescription)"
        }
    }

    /// Loads now/next for a channel into the guide cache (cheap: `get_short_epg`).
    func loadNowNext(for stream: LiveStream) async -> (now: EPGProgramme?, next: EPGProgramme?) {
        guard let client, let profileID else { return (nil, nil) }
        if let cached = catalog()?.nowNext(channelID: stream.epgChannelID ?? "\(stream.id)"), cached.now != nil { return cached }
        guard let list = try? await client.shortEPG(streamID: stream.id, limit: 4), !list.isEmpty else { return (nil, nil) }
        let channelID = stream.epgChannelID ?? "\(stream.id)"
        let fixed = list.map { p -> EPGProgramme in var q = p; q.channelID = channelID; return shift(q) }
        try? await sync.storeProgrammes(fixed, profileID: profileID)
        let now = fixed.first { $0.isLive() }
        return (now, fixed.first { $0.start >= (now?.end ?? Date()) })
    }

    /// Applies Settings › Interface › EPG time offset.
    func shift(_ p: EPGProgramme) -> EPGProgramme {
        guard interface.epgOffsetHours != 0 else { return p }
        var q = p
        let d = TimeInterval(interface.epgOffsetHours * 3600)
        q.start += d
        q.end += d
        return q
    }

    // MARK: Playback

    func play(_ content: PlaybackRequest.Content, recordOnStart: Bool = false) {
        nowPlaying = PlaybackRequest(content: content, recordOnStart: recordOnStart)
    }

    /// Writes favourites and continue-watching for the Top Shelf extension.
    func updateTopShelf() {
        guard let lib = catalog() else { return }
        let cw = lib.continueWatching(limit: 10).map { r -> TopShelfSnapshot.Item in
            let link = r.kind == .movie ? "\(AppConfig.urlScheme)://play/movie/\(r.itemID)"
                : "\(AppConfig.urlScheme)://play/episode/\(r.itemID)?series=\(r.seriesID ?? 0)"
            return .init(title: r.title, imageURL: r.imageURL, deepLink: URL(string: link)!, progress: r.progress)
        }
        // Top Shelf is outside the app's PIN, so locked or hidden channels never go there.
        let blocked = blockedLiveCategoryIDs(ignoringUnlock: true)
        let favs = lib.favourites(.live).filter { f in
            !blocked.contains(lib.channel(streamID: f.itemID)?.categoryID ?? "")
        }.prefix(10).map {
            TopShelfSnapshot.Item(title: $0.title, imageURL: $0.imageURL, deepLink: URL(string: "\(AppConfig.urlScheme)://play/live/\($0.itemID)")!)
        }
        TopShelfSnapshot(continueWatching: cw, favouriteChannels: Array(favs)).save(appGroup: AppConfig.appGroup)
        #if os(tvOS)
        TVTopShelfContentProvider.topShelfContentDidChange()
        #else
        WidgetCenter.shared.reloadAllTimelines()  // the Home Screen widget shows the same snapshot
        #endif
    }

    /// Handles `tse-s-iptv://play/live/123`, `tse-s-iptv://play/movie/45` and `tse-s-iptv://play/episode/6?series=7`
    /// from the Top Shelf.
    func open(_ url: URL) {
        guard url.scheme == AppConfig.urlScheme, url.host == "play", let lib = catalog() else { return }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, let id = Int(parts[1]) else { return }
        switch parts[0] {
        case "live":
            guard let cached = lib.channel(streamID: id),
                  !blockedLiveCategoryIDs(ignoringUnlock: true).contains(cached.categoryID ?? "") else { return }
            play(.live(cached.liveStream, list: [cached.liveStream]))
        case "movie":
            if let r = lib.record(for: .movie, itemID: id) {
                play(.film(VODStream(id: id, name: r.title, posterURL: r.imageURL, containerExtension: r.containerExtension ?? "mp4")))
            }
        case "episode":
            if let r = lib.record(for: .series, itemID: id) {
                var ep = Episode(id: id, episodeNumber: 0, season: 0, title: r.subtitle ?? r.title, containerExtension: r.containerExtension ?? "mp4")
                ep.imageURL = r.imageURL
                play(.episode(ep, seriesID: r.seriesID ?? 0, seriesName: r.title, artwork: r.imageURL))
            }
        default: break
        }
    }

    // MARK: Recording

    private func startScheduler() {
        guard AppConfig.recordingEnabled else { return }
        recordings.startScheduler(
            client: { [weak self] in self?.client },
            streamLookup: { [weak self] id in self?.catalog()?.channel(streamID: id)?.liveStream },
            isWatching: { [weak self] in self?.isPlaying ?? false })
    }

    /// Keeps the Apple TV awake while something is recording or playing.
    func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = recordings.isRecording || isPlaying
    }

    func applyAutoClean() async {
        let removed = await library.applyAutoClean(recordings.settings.autoClean)
        if !removed.isEmpty { toast = "Auto-clean removed \(removed.count) item\(removed.count == 1 ? "" : "s")" }
    }

    // MARK: Parental controls

    /// Live TV categories whose channels are kept out of lists right now: hidden ones, and locked ones
    /// until the PIN is entered.
    func blockedLiveCategoryIDs() -> Set<String> {
        blockedLiveCategoryIDs(ignoringUnlock: false)
    }

    /// Treats locked categories as locked even after the PIN was entered: for places outside the app's
    /// PIN (Top Shelf, deep links).
    func blockedLiveCategoryIDs(ignoringUnlock: Bool) -> Set<String> {
        guard let lib = catalog(), let profileID else { return [] }
        var ids = Set(lib.categories(.live, includeHidden: true).filter(\.isHidden).map(\.categoryID))
        if parental.hasPIN && (ignoringUnlock || !parental.isUnlocked) { ids.formUnion(parental.lockedIDs(profileID)) }
        return ids
    }
}

/// Settings › Parental controls: a 4–6 digit PIN, kept in the Keychain, and the live TV categories it locks.
/// Entering the PIN unlocks everything until the app goes to the background.
@MainActor
@Observable
final class ParentalControls {
    private let vault = CredentialVault(service: "cloud.thesoftwareengineer.tse-s-iptv.parental")
    /// The vault is keyed by UUID; there is one PIN per Apple TV, so it uses this fixed one.
    private static let pinAccount = UUID(uuidString: "00000000-0000-0000-0000-00000000A11C")!
    private static let lockedKeyPrefix = "tse-s-iptv.parental.locked."
    private let defaults: UserDefaults

    private(set) var hasPIN: Bool
    private(set) var isUnlocked = false
    /// Locked live TV category IDs per profile (category IDs are only unique within one provider).
    /// Read from views, so filling it must not count as a change; `revision` is what views watch.
    @ObservationIgnored private var locked: [UUID: Set<String>] = [:]
    private var revision = 0

    static let pinLengths = 4...6

    init(defaults: UserDefaults) {
        self.defaults = defaults
        hasPIN = vault.password(for: Self.pinAccount) != nil
    }

    static func isValidPIN(_ pin: String) -> Bool {
        pinLengths.contains(pin.count) && pin.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Checks the PIN and, if it's right, unlocks until the app goes to the background.
    func unlock(with pin: String) -> Bool {
        guard let saved = vault.password(for: Self.pinAccount), saved == pin else { return false }
        isUnlocked = true
        return true
    }

    func setPIN(_ pin: String) throws {
        guard Self.isValidPIN(pin) else { return }
        try vault.setPassword(pin, for: Self.pinAccount)
        hasPIN = true
        isUnlocked = true
    }

    /// Turning the PIN off unlocks every category too: a lock nobody can open would be no use.
    func removePIN() {
        vault.removePassword(for: Self.pinAccount)
        hasPIN = false
        isUnlocked = false
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.lockedKeyPrefix) {
            defaults.removeObject(forKey: key)
        }
        locked = [:]
        revision += 1
    }

    func lock() { isUnlocked = false }

    /// True when the category needs the PIN right now.
    func needsPIN(_ categoryID: String?, profile: UUID?) -> Bool {
        guard hasPIN, !isUnlocked, let categoryID, let profile else { return false }
        return lockedIDs(profile).contains(categoryID)
    }

    /// True when the category is set to locked, whether or not the PIN has been entered.
    func isMarkedLocked(_ categoryID: String, profile: UUID?) -> Bool {
        guard hasPIN, let profile else { return false }
        return lockedIDs(profile).contains(categoryID)
    }

    func setLocked(_ categoryID: String, _ value: Bool, profile: UUID) {
        var ids = lockedIDs(profile)
        if value { ids.insert(categoryID) } else { ids.remove(categoryID) }
        locked[profile] = ids
        revision += 1
        defaults.set(Array(ids), forKey: Self.lockedKeyPrefix + profile.uuidString)
    }

    func lockedIDs(_ profile: UUID) -> Set<String> {
        _ = revision
        if let ids = locked[profile] { return ids }
        let ids = Set(defaults.stringArray(forKey: Self.lockedKeyPrefix + profile.uuidString) ?? [])
        locked[profile] = ids
        return ids
    }
}
