import Foundation
import SwiftData
import Testing
@testable import CatalogStore
import XtreamKit

@Suite("Catalogue store")
@MainActor
struct CatalogStoreTests {
    let container: ModelContainer
    let profile = UUID()

    init() throws {
        container = try CatalogSchema.makeContainer(inMemory: true)
    }

    @Test func favouritesToggle() {
        let lib = CatalogLibrary(context: container.mainContext, profileID: profile)
        #expect(!lib.isFavourite(.live, 7))
        #expect(lib.toggleFavourite(.live, itemID: 7, title: "Seven", imageURL: nil))
        #expect(lib.isFavourite(.live, 7))
        #expect(lib.favourites(.live).map(\.title) == ["Seven"])
        #expect(!lib.toggleFavourite(.live, itemID: 7, title: "Seven", imageURL: nil))
        #expect(lib.favourites(.live).isEmpty)
        // Profiles don't see each other's favourites.
        lib.toggleFavourite(.movie, itemID: 1, title: "F", imageURL: nil)
        #expect(CatalogLibrary(context: container.mainContext, profileID: UUID()).favourites(.movie).isEmpty)
    }

    @Test func resumePoints() {
        let lib = CatalogLibrary(context: container.mainContext, profileID: profile)
        lib.saveProgress(kind: .movie, itemID: 1, title: "Film", position: 10, duration: 6000)
        #expect(lib.resumePosition(kind: .movie, itemID: 1) == nil, "under 30 s is not worth resuming")
        lib.saveProgress(kind: .movie, itemID: 1, title: "Film", position: 1200, duration: 6000)
        #expect(lib.resumePosition(kind: .movie, itemID: 1) == 1200)
        #expect(lib.continueWatching().map(\.itemID) == [1])
        lib.saveProgress(kind: .movie, itemID: 1, title: "Film", position: 5950, duration: 6000)
        #expect(lib.resumePosition(kind: .movie, itemID: 1) == nil, "finished")
        #expect(lib.continueWatching().isEmpty)

        lib.saveProgress(kind: .live, itemID: 101, title: "Clock", position: 0, duration: 0)
        #expect(lib.recentChannels().map(\.itemID) == [101])
    }

    @Test func clearingContinueWatching() {
        let lib = CatalogLibrary(context: container.mainContext, profileID: UUID())
        lib.saveProgress(kind: .movie, itemID: 1, title: "Film", position: 600, duration: 3600)
        lib.saveProgress(kind: .series, itemID: 2, title: "Episode", position: 300, duration: 1800)
        lib.saveProgress(kind: .movie, itemID: 3, title: "Another", position: 900, duration: 3600)
        lib.saveProgress(kind: .live, itemID: 9, title: "Channel", position: 0, duration: 0)
        #expect(lib.continueWatching().count == 3)

        lib.removeFromContinueWatching(kind: .movie, itemID: 1)
        #expect(Set(lib.continueWatching().map(\.itemID)) == [2, 3])
        #expect(lib.resumePosition(kind: .movie, itemID: 1) == nil, "starts from the beginning")

        lib.clearContinueWatching()
        #expect(lib.continueWatching().isEmpty)
        #expect(lib.recentChannels().map(\.itemID) == [9], "recently watched channels stay")
    }

    @Test func pagedChannelQueriesAndSearch() async throws {
        let sync = CatalogSync(modelContainer: container)
        _ = sync
        let ctx = container.mainContext
        for i in 0..<500 {
            ctx.insert(CachedChannel(profileID: profile, stream: LiveStream(id: i, name: i % 2 == 0 ? "Sport \(i)" : "Café News \(i)",
                                                                             categoryID: i < 250 ? "a" : "b"), sortIndex: i))
        }
        try ctx.save()
        let lib = CatalogLibrary(context: ctx, profileID: profile)
        #expect(lib.channels(categoryID: "a", limit: 100).count == 100)
        #expect(lib.channels(categoryID: "a", offset: 200, limit: 100).count == 50)
        #expect(lib.channels(categoryID: nil, offset: 0, limit: 1).first?.streamID == 0)
        #expect(lib.channels(categoryID: nil, search: "cafe news 49", limit: 50).map(\.streamID).contains(49), "diacritic-insensitive search")
        #expect(lib.channel(streamID: 42)?.name == "Sport 42")
    }

    @Test func categorySearch() throws {
        let ctx = container.mainContext
        let names = ["UK | SPORTS", "UK | Entertainment", "FR | Sports", "Ciné Classics", "USA | Sports HD"]
        for (i, n) in names.enumerated() {
            ctx.insert(CachedCategory(profileID: profile, kind: .live, category: XtreamCategory(id: "\(i)", name: n), sortIndex: i))
        }
        let hidden = CachedCategory(profileID: profile, kind: .live, category: XtreamCategory(id: "9", name: "UK | Sports Extra"), sortIndex: 9)
        hidden.isHidden = true
        ctx.insert(hidden)
        ctx.insert(CachedCategory(profileID: profile, kind: .movie, category: XtreamCategory(id: "m", name: "UK | Sports films"), sortIndex: 0))
        try ctx.save()
        let lib = CatalogLibrary(context: ctx, profileID: profile)
        #expect(lib.categories(.live, matching: "uk sport").map(\.name) == ["UK | SPORTS"])
        #expect(lib.categories(.live, matching: "sports").map(\.name) == ["UK | SPORTS", "FR | Sports", "USA | Sports HD"])
        #expect(lib.categories(.live, matching: "cine").map(\.name) == ["Ciné Classics"], "accent-insensitive")
        #expect(lib.categories(.live, matching: "uk | sport", includeHidden: true).count == 2)
        #expect(lib.categories(.live, matching: "  ").isEmpty)
        #expect(lib.categories(.movie, matching: "sport").count == 1)
        #expect(CatalogLibrary(context: ctx, profileID: UUID()).categories(.live, matching: "uk").isEmpty)
    }

    @Test func nowNextFromStoredGuide() async throws {
        let sync = CatalogSync(modelContainer: container)
        let now = Date()
        let progs = (0..<4).map { i in
            EPGProgramme(channelID: "c1", title: "P\(i)", start: now.addingTimeInterval(Double(i - 1) * 1800 + 60),
                         end: now.addingTimeInterval(Double(i) * 1800 + 60))
        }
        try await sync.storeProgrammes(progs, profileID: profile)
        let lib = CatalogLibrary(context: container.mainContext, profileID: profile)
        let nn = lib.nowNext(channelID: "c1", at: now)
        #expect(nn.now?.title == "P0")
        #expect(nn.next?.title == "P1")
    }

    @Test func stalenessWithoutRefresh() async {
        let sync = CatalogSync(modelContainer: container)
        #expect(await sync.isStale(profileID: profile, kind: .live))
    }

    @Test func profileStoreKeepsPasswordOutOfDefaults() throws {
        KeychainTestLock.lock.lock()
        defer { KeychainTestLock.lock.unlock() }
        let defaults = UserDefaults(suiteName: "test.profiles.\(UUID())")!
        // A vault in a test-only service so the developer's real Keychain items are untouched.
        let vault = CredentialVault(service: "cloud.thesoftwareengineer.tse-s-iptv.tests.\(UUID())")
        let store = ProfileStore(defaults: defaults, vault: vault)
        let creds = XtreamCredentials(server: URL(string: "http://h:8080")!, username: "u", password: "pa55word")
        do {
            let p = try store.add(name: "Home", credentials: creds)
            #expect(store.activeProfile?.id == p.id)
            let raw = String(decoding: defaults.data(forKey: "tse-s-iptv.profiles") ?? Data(), as: UTF8.self)
            #expect(!raw.contains("pa55word"))
            #expect(store.credentials(for: p)?.password == "pa55word")
            store.remove(p)
            #expect(store.profiles.isEmpty)
        } catch {
            // Command-line `swift test` on macOS may have no Keychain access; the app target always does.
            withKnownIssue("Keychain unavailable in this test host") { throw error }
        }
    }
}

/// Runs only when the Docker test server is up: `TSES_TEST_SERVER=http://localhost:8080 swift test`.
@Suite("Sync against the test server", .enabled(if: ProcessInfo.processInfo.environment["TSES_TEST_SERVER"] != nil))
@MainActor
struct CatalogSyncIntegrationTests {
    @Test func loginRefreshAndQuery() async throws {
        let base = try #require(ProcessInfo.processInfo.environment["TSES_TEST_SERVER"])
        let creds = try #require(XtreamCredentials(serverString: base, username: "demo", password: "demo"))
        let client = XtreamClient(credentials: creds)
        let login = try await client.login()
        #expect(login.userInfo.isActive)

        await #expect(throws: XtreamError.invalidCredentials) {
            try await XtreamClient(credentials: XtreamCredentials(server: creds.server, username: "demo", password: "bad")).login()
        }

        let container = try CatalogSchema.makeContainer(inMemory: true)
        let sync = CatalogSync(modelContainer: container)
        let profile = UUID()
        let refreshed = try await sync.refreshIfNeeded(client: client, profileID: profile)
        #expect(Set(refreshed) == Set(ContentKind.allCases))
        #expect(try await sync.refreshIfNeeded(client: client, profileID: profile).isEmpty, "fresh for 12 hours")

        let lib = CatalogLibrary(context: container.mainContext, profileID: profile)
        let cats = lib.categories(.live)
        #expect(cats.count == 3)
        let channels = lib.channels(categoryID: "1")
        #expect(channels.map(\.streamID) == [101, 102])

        let epg = try await client.shortEPG(streamID: 101, limit: 2)
        #expect(epg.count == 2)
        let guide = try await client.fullGuide(channelIDs: ["clock.tse-s"])
        #expect(guide.count > 40)
        let archive = try await client.catchUpEPG(streamID: 101)
        #expect(archive.contains { $0.hasArchive })

        let series = try await client.seriesInfo(id: 5001)
        #expect(series.episodesBySeason[2]?.count == 2)
        try await client.ensureConnectionsAvailable()
    }
}
