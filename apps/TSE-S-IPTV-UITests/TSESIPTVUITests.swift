import StoreKitTest
import XCTest

/// Remote-driven UI tests. The login test needs the Docker test server on http://localhost:8080
/// (`docker compose up` in testserver/); Debug builds pre-fill the demo login.
@MainActor
final class TSESIPTVUITests: XCTestCase {
    private var remote: XCUIRemote { XCUIRemote.shared }
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--reset-for-ui-tests"]
        app.launch()
    }

    func testWelcomeExplainsThereIsNoContent() {
        XCTAssertTrue(app.staticTexts["Welcome to TSE\u{2011}S IPTV"].waitForExistence(timeout: 10))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Bring your own provider"].waitForExistence(timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Sign in to your provider"].waitForExistence(timeout: 5))
    }

    func testLoginBrowseAndPlay() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        XCTAssertTrue(app.staticTexts["Welcome to TSE\u{2011}S IPTV"].waitForExistence(timeout: 10))
        remote.press(.select)
        remote.press(.select)

        // Debug builds pre-fill server, demo / demo: move focus to Sign In and press it.
        let signIn = app.buttons["Sign In"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 5))
        for _ in 0..<8 where !signIn.hasFocus { remote.press(.down) }
        XCTAssertTrue(signIn.hasFocus)
        remote.press(.select)

        // Home appears once the playlist loads.
        XCTAssertTrue(app.staticTexts["TSE-S IPTV"].waitForExistence(timeout: 30))
        sleep(4)  // let artwork load
        snapshot("1-Home")

        // Live TV tab: open the first channel.
        remote.press(.up)
        remote.press(.right)
        remote.press(.select)
        remote.press(.down)
        let allChannels = app.buttons["All channels"]
        if allChannels.waitForExistence(timeout: 10) {
            for _ in 0..<4 where !allChannels.hasFocus { remote.press(.down) }
            remote.press(.select)
            sleep(2)
            snapshot("2-LiveTV")
            remote.press(.right)
            remote.press(.select)
            // The player shows the LIVE badge in its info bar.
            XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 15))
            sleep(2)
            snapshot("3-Player")
            remote.press(.menu)
        }
    }

    func testSignOutReturnsToWelcome() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        XCTAssertTrue(app.staticTexts["Welcome to TSE\u{2011}S IPTV"].waitForExistence(timeout: 10))
        remote.press(.select)
        remote.press(.select)
        let signIn = app.buttons["Sign In"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 5))
        for _ in 0..<8 where !signIn.hasFocus { remote.press(.down) }
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["TSE-S IPTV"].waitForExistence(timeout: 30))

        // Tab bar: move to Settings, then Profiles.
        remote.press(.up)
        for _ in 0..<6 { remote.press(.right) }
        let profiles = app.cells["Profiles"]  // in a tvOS List the cell holds focus
        XCTAssertTrue(profiles.waitForExistence(timeout: 5))
        remote.press(.down)
        for _ in 0..<4 where !profiles.hasFocus { remote.press(.down) }
        remote.press(.select)

        let signOut = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Sign Out of'")).firstMatch
        XCTAssertTrue(signOut.waitForExistence(timeout: 5))
        for _ in 0..<12 where !signOut.hasFocus { remote.press(.down) }
        XCTAssertTrue(signOut.hasFocus)
        remote.press(.select)

        // Confirm in the dialog.
        let confirm = app.buttons.matching(identifier: "Sign Out").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        // Cancel has focus by default; Sign Out is to its right.
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Welcome to TSE\u{2011}S IPTV"].waitForExistence(timeout: 10))
    }

    /// MKV films play in both builds (both have FFmpeg): VP9 in software through FFmpeg, the rest in hardware.
    func testMKVFilms() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        try signInToTestServer()

        // Films tab.
        remote.press(.up)
        remote.press(.right)  // Live TV (tab buttons don't report focus, so count presses)
        remote.press(.right)  // Films
        remote.press(.select)
        sleep(1)

        for (title, shot) in [("VP9 + AC-3", "4-MKV-VP9"), ("HEVC 10-bit + E-AC-3 5.1", "5-MKV-HEVC10"),
                              ("H.264 + AAC (MKV)", "6-MKV-H264-AAC"), ("H.264 + AC-3 (MKV)", "7-MKV-H264-AC3")] {
            let film = app.buttons[title]
            // Past the search keyboard, down to the first row of posters, then along to the film. The row is
            // lazy: posters far from the focused one aren't there until the row scrolls near them.
            let firstFilm = app.buttons["H.264 + AAC (720p)"]
            XCTAssertTrue(firstFilm.waitForExistence(timeout: 15) || film.exists, title)
            for _ in 0..<4 where !firstFilm.hasFocus && !(film.exists && film.hasFocus) { remote.press(.down) }
            for _ in 0..<12 where !(film.exists && film.hasFocus) { remote.press(.right) }
            for _ in 0..<14 where !(film.exists && film.hasFocus) { remote.press(.left) }
            XCTAssertTrue(film.hasFocus, title)
            remote.press(.select)

            let play = app.buttons["Play"]
            XCTAssertTrue(play.waitForExistence(timeout: 10), title)
            for _ in 0..<4 where !play.hasFocus { remote.press(.down) }
            XCTAssertTrue(play.hasFocus, title)
            remote.press(.select)

            sleep(10)
            snapshot(shot)
            let failed = app.staticTexts["Can't play this"]
            XCTAssertFalse(failed.exists, "\(title): the player showed an error")
            remote.press(.menu)  // leave the player
            sleep(1)
            remote.press(.menu)  // back from the film page
            sleep(1)
        }
    }

    /// Search finds categories: Live TV search jumps to the category; Films search lists matching categories.
    func testCategorySearch() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        try signInToTestServer()

        // Live TV → Search → "codec" → the Codec Lab category.
        remote.press(.up)
        remote.press(.right)
        remote.press(.select)
        remote.press(.down)
        let search = app.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        for _ in 0..<4 where !search.hasFocus { remote.press(.up) }
        XCTAssertTrue(search.hasFocus)
        remote.press(.select)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("codec")
        let category = app.buttons["Category: Codec Lab"]
        XCTAssertTrue(category.waitForExistence(timeout: 5))
        snapshot("8-Search-LiveCategories")
        for _ in 0..<8 where !category.hasFocus { remote.press(.down) }
        XCTAssertTrue(category.hasFocus)
        remote.press(.select)
        let codecLab = app.buttons["Codec Lab"]
        XCTAssertTrue(codecLab.waitForExistence(timeout: 5))
        XCTAssertTrue(codecLab.isSelected, "picking a category from search shows it in Live TV")

        // Films → search "decoder" → the Decoder Test Matrix category, which opens its own page.
        remote.press(.menu)
        remote.press(.right)  // Films
        remote.press(.select)
        sleep(1)
        let filmField = app.searchFields.firstMatch
        XCTAssertTrue(filmField.waitForExistence(timeout: 5))
        remote.press(.select)
        filmField.typeText("decoder")
        let matrix = app.buttons["Category: Decoder Test Matrix"]
        XCTAssertTrue(matrix.waitForExistence(timeout: 5))
        for _ in 0..<8 where !matrix.hasFocus { remote.press(.down) }
        XCTAssertTrue(matrix.hasFocus)
        snapshot("9-Search-FilmCategories")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Decoder Test Matrix"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["H.264 + AAC (720p)"].waitForExistence(timeout: 5), "the category page lists its films")
        snapshot("10-CategoryPage")
    }

    /// An account with one connection: recording the channel being watched shares that connection,
    /// and the player follows the recording instead of failing with "1 of 1 connections in use".
    func testRecordWhileWatchingOnOneConnection() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        app.terminate()
        app.launchEnvironment["TSES_TEST_USER"] = "limited"
        app.launch()
        try signInToTestServer()

        // Live TV › All channels › first channel.
        remote.press(.up)
        remote.press(.right)
        remote.press(.select)
        remote.press(.down)
        let allChannels = app.buttons["All channels"]
        XCTAssertTrue(allChannels.waitForExistence(timeout: 10))
        for _ in 0..<4 where !allChannels.hasFocus { remote.press(.down) }
        remote.press(.select)
        sleep(2)
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 15))
        sleep(3)

        // Record: double-press Play/Pause.
        remote.press(.playPause)
        remote.press(.playPause)
        let sharing = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'All your connections are in use'")).firstMatch
        XCTAssertTrue(sharing.waitForExistence(timeout: 10), "the player explains it will follow the recording")
        let recording = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Recording '")).firstMatch
        XCTAssertTrue(recording.waitForExistence(timeout: 60), "the recording started on the shared connection")
        sleep(6)
        remote.press(.select)  // show the info bar
        XCTAssertTrue(app.staticTexts["Behind live, watching from the recording"].waitForExistence(timeout: 5))
        snapshot("11-WatchingFromRecording")
        XCTAssertFalse(app.staticTexts["Can't play this"].exists, "playback carries on from the recording")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'connections'")).firstMatch.exists)

        // Stop recording: the connection is free again and the player goes back to the live stream.
        remote.press(.playPause)
        remote.press(.playPause)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Recording stopped'")).firstMatch
            .waitForExistence(timeout: 10))
        // The player waits until the provider has released the recorder's connection, then goes back to live.
        let behind = app.staticTexts["Behind live, watching from the recording"]
        var backToLive = false
        for _ in 0..<25 {
            if app.staticTexts["LIVE"].exists { backToLive = true; break }
            if !behind.exists { remote.press(.select) }  // the info bar hides itself: bring it back
            sleep(3)
        }
        XCTAssertTrue(backToLive, "back on the live stream")
        sleep(4)
        snapshot("12-BackToLive")
        XCTAssertFalse(app.staticTexts["Can't play this"].exists, "back on the live stream")
        remote.press(.menu)
    }

    /// Record a channel for a few seconds, then play the recording from Library › Recordings.
    func testRecordingPlays() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        try signInToTestServer()

        // Live TV › All channels › first channel.
        remote.press(.up)
        remote.press(.right)
        remote.press(.select)
        remote.press(.down)
        let allChannels = app.buttons["All channels"]
        XCTAssertTrue(allChannels.waitForExistence(timeout: 10))
        for _ in 0..<4 where !allChannels.hasFocus { remote.press(.down) }
        remote.press(.select)
        sleep(2)
        remote.press(.right)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 15))
        sleep(2)

        // Record for a while: double-press Play/Pause to start and to stop.
        remote.press(.playPause)
        remote.press(.playPause)
        let started = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Recording '")).firstMatch
        XCTAssertTrue(started.waitForExistence(timeout: 20), "the recording started")
        sleep(15)
        remote.press(.playPause)
        remote.press(.playPause)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Recording stopped'")).firstMatch
            .waitForExistence(timeout: 10))
        sleep(2)
        remote.press(.menu)  // close the player
        sleep(2)

        // Library (from Live TV: three to the right), then the first recording.
        remote.press(.up)
        for _ in 0..<3 { remote.press(.right) }
        sleep(1)
        let recordings = app.buttons["Recordings"]
        XCTAssertTrue(recordings.waitForExistence(timeout: 5))
        remote.press(.down)
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS 'TSE-S Clock'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "the recording is listed")
        for _ in 0..<3 where !item.hasFocus { remote.press(.right) }
        XCTAssertTrue(item.hasFocus)
        snapshot("Recordings")
        remote.press(.select)
        sleep(12)
        snapshot("Recording playing")
        XCTAssertFalse(app.staticTexts["Can't play this"].exists, "the recording plays")
        remote.press(.select)  // show the info bar
        let time = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:0[5-9]|0:1[0-9]'")).firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 5), "playback has moved on")
        remote.press(.menu)
    }

    /// Settings › Interface › Sort channels by: the picker's page lists the choices.
    func testInterfacePickerOpens() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        try signInToTestServer()
        remote.press(.up)
        for _ in 0..<6 { remote.press(.right) }
        let interface = app.cells["Interface"]
        XCTAssertTrue(interface.waitForExistence(timeout: 5))
        remote.press(.down)
        for _ in 0..<8 where !interface.hasFocus { remote.press(.down) }
        XCTAssertTrue(interface.hasFocus)
        remote.press(.select)

        let sort = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Sort channels by'")).firstMatch
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        for _ in 0..<6 where !sort.hasFocus { remote.press(.down) }
        XCTAssertTrue(sort.hasFocus)
        remote.press(.select)
        sleep(2)
        snapshot("Sort channels by")
        let choice = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Channel number'")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "the Sort channels by choices are blank")

        // Choose Channel number: back on Interface, the row shows it.
        let number = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Channel number'")).firstMatch
        for _ in 0..<3 where !number.hasFocus { remote.press(.down) }
        XCTAssertTrue(number.hasFocus)
        remote.press(.select)
        let chosen = app.cells.matching(NSPredicate(format: "label CONTAINS 'Sort channels by' AND label CONTAINS 'Channel number'")).firstMatch
        XCTAssertTrue(chosen.waitForExistence(timeout: 5), "Interface shows the new choice")
        snapshot("Sort channels by chosen")
    }

    /// A film with ten audio languages and ten subtitles: the options panel stays on screen, its track
    /// columns scroll, and the decoder choice (now for films too) is there beside them.
    func testManyLanguagesPanel() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        app.terminate()
        app.launchArguments = ["--reset-for-ui-tests", "--ui-test-open-options"]
        app.launch()
        try signInToTestServer()

        remote.press(.up)
        remote.press(.right)  // Live TV
        remote.press(.right)  // Films
        remote.press(.select)
        sleep(1)
        let film = app.buttons["Ten Languages (MKV)"]
        let firstFilm = app.buttons["H.264 + AAC (720p)"]
        XCTAssertTrue(firstFilm.waitForExistence(timeout: 15))
        for _ in 0..<4 where !firstFilm.hasFocus { remote.press(.down) }
        for _ in 0..<12 where !(film.exists && film.hasFocus) { remote.press(.right) }
        XCTAssertTrue(film.hasFocus)
        remote.press(.select)
        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        for _ in 0..<4 where !play.hasFocus { remote.press(.down) }
        remote.press(.select)

        // The flag opens the panel once the film plays.
        let decoder = app.staticTexts["Decoder for this film"]
        XCTAssertTrue(decoder.waitForExistence(timeout: 20), "films choose hardware or software")
        let window = app.windows.firstMatch.frame
        snapshot("Options-many-languages")

        // Down the audio column to the last language: it scrolls into view.
        let audio = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'English' OR label CONTAINS[c] 'eng'")).firstMatch
        XCTAssertTrue(audio.exists, "audio tracks listed")
        for _ in 0..<12 { remote.press(.down) }
        sleep(1)
        let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(focused.exists)
        XCTAssertTrue(window.contains(CGPoint(x: focused.frame.midX, y: focused.frame.midY)), "the focused track is on screen")
        XCTAssertTrue(focused.label.localizedCaseInsensitiveContains("tur") || focused.label.localizedCaseInsensitiveContains("Turkish"),
                      "reached the last language, got \(focused.label)")
        XCTAssertTrue(decoder.isHittable || window.contains(CGPoint(x: decoder.frame.midX, y: decoder.frame.midY)), "decoder still in view")
        snapshot("Options-scrolled")
    }

    /// App Store screenshot of Home: part-way through a film, so Continue Watching shows above New Films.
    func testAppStoreHomeScreenshot() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        try signInToTestServer()

        remote.press(.up)
        remote.press(.right)  // Live TV
        remote.press(.right)  // Films
        remote.press(.select)
        sleep(1)
        let film = app.buttons["Three Minutes"]
        let firstFilm = app.buttons["H.264 + AAC (720p)"]
        XCTAssertTrue(firstFilm.waitForExistence(timeout: 15))
        for _ in 0..<4 where !firstFilm.hasFocus { remote.press(.down) }
        for _ in 0..<20 where !(film.exists && film.hasFocus) { remote.press(.right) }
        XCTAssertTrue(film.hasFocus)
        remote.press(.select)
        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        for _ in 0..<4 where !play.hasFocus { remote.press(.down) }
        remote.press(.select)
        // Skip ahead past 30 s, the least Continue Watching keeps.
        let past30 = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:[3-5][0-9]|[1-2]:[0-9]{2}'")).firstMatch
        XCTAssertTrue(app.staticTexts["Three Minutes"].waitForExistence(timeout: 20))
        for _ in 0..<15 where !past30.exists { remote.press(.right); sleep(1) }
        XCTAssertTrue(past30.exists, "skipped past 30 s")
        sleep(2)
        remote.press(.menu)  // leave the player, which saves where it stopped
        sleep(2)
        remote.press(.menu)  // back from the film page
        sleep(1)
        remote.press(.menu)  // up to the tab bar
        sleep(1)
        let home = app.buttons["Home"]
        for _ in 0..<6 where !home.hasFocus { remote.press(.left) }
        XCTAssertTrue(home.hasFocus, "Home tab focused")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 20))
        sleep(5)  // artwork
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "AppStore-Home"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Settings › About › Licences: the source link, the notices (FFmpeg among them) and the licence texts.
    func testLicencesPage() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        try signInToTestServer()
        remote.press(.up)
        for _ in 0..<6 { remote.press(.right) }  // Settings
        let about = app.cells["About"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        remote.press(.down)
        for _ in 0..<20 where !about.hasFocus { remote.press(.down) }
        XCTAssertTrue(about.hasFocus)
        remote.press(.select)
        let licences = app.buttons["Licences and source code"]
        XCTAssertTrue(licences.waitForExistence(timeout: 5))
        for _ in 0..<12 where !licences.hasFocus { remote.press(.down) }
        XCTAssertTrue(licences.hasFocus)
        remote.press(.select)
        let notices = app.buttons["Third-party notices"]
        XCTAssertTrue(notices.waitForExistence(timeout: 5))
        snapshot("Licences")
        // Focus starts on the source link, just above the notices.
        remote.press(.down)
        sleep(1)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["TSE-S IPTV: THIRD-PARTY NOTICES"].waitForExistence(timeout: 5))
        let ffmpeg = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'FFmpeg 8.1.2'")).firstMatch
        for _ in 0..<12 where !ffmpeg.exists { remote.press(.down) }
        XCTAssertTrue(ffmpeg.exists, "the notices list FFmpeg")
        snapshot("Notices")
    }

    /// Live TV › a channel › right: the Guide button takes focus and opens the guide.
    func testGuideOpensFromLiveTV() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        try signInToTestServer()
        remote.press(.up)
        remote.press(.right)  // Live TV
        remote.press(.select)
        sleep(2)
        let allChannels = app.buttons["All channels"]
        XCTAssertTrue(allChannels.waitForExistence(timeout: 10))
        remote.press(.down)
        for _ in 0..<4 where !allChannels.hasFocus { remote.press(.down) }
        remote.press(.select)
        sleep(2)
        remote.press(.right)  // into the channel list, top channel
        sleep(1)
        remote.press(.right)  // across to the Guide button
        sleep(1)
        let guide = app.buttons["Guide"]
        XCTAssertTrue(guide.exists)
        snapshot("Guide-button")
        XCTAssertTrue(guide.hasFocus, "one press right from the channel list reaches the Guide button")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Guide"].waitForExistence(timeout: 5), "the guide opens")
        sleep(3)
        remote.press(.right)  // move along the first row, so a programme is focused
        sleep(1)
        snapshot("Guide")
    }

    private func signInToTestServer() throws {
        XCTAssertTrue(app.staticTexts["Welcome to TSE\u{2011}S IPTV"].waitForExistence(timeout: 10))
        remote.press(.select)
        remote.press(.select)
        let signIn = app.buttons["Sign In"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 5))
        for _ in 0..<8 where !signIn.hasFocus { remote.press(.down) }
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["TSE-S IPTV"].waitForExistence(timeout: 30))
    }

    /// The tip jar, for the In-App Purchase review screenshots. Uses the scheme's TipJar.storekit, so it
    /// runs in the simulator without App Store Connect.
    func testTipJarReviewScreenshot() throws {
        // Command-line test runs don't apply the scheme's StoreKit file, so start a test session from it here.
        let config = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Config/TipJar.storekit").standardizedFileURL
        let session = try SKTestSession(contentsOf: config)
        session.disableDialogs = true
        session.clearTransactions()
        app.terminate()
        app.launchArguments = ["--reset-for-ui-tests", "--show-tip-jar"]
        app.launch()
        for name in ["Small Tip", "Medium Tip", "Large Tip"] {
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 15), "\(name) missing: is TipJar.storekit selected in the scheme?")
        }
        sleep(1)
        snapshot("Tip jar")
    }

    /// Screenshots are kept in the test results (and make a start on App Store screenshots).
    private func snapshot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// A stream that never delivers (as with a VPN down): the player tries the other decoder, then says
    /// so instead of leaving a blank screen. Needs `docker compose --profile faults up` (Toxiproxy).
    func testStalledStreamShowsAnError() throws {
        try XCTSkipUnless(url("http://localhost:8474/version"), "Start the test server with --profile faults to run this test")
        app.terminate()
        app.launchEnvironment["TSES_TEST_SERVER_URL"] = "http://localhost:8081"
        app.launch()
        try signInToTestServer()

        remote.press(.up)
        remote.press(.right)
        remote.press(.select)
        remote.press(.down)
        let allChannels = app.buttons["All channels"]
        XCTAssertTrue(allChannels.waitForExistence(timeout: 10))
        for _ in 0..<4 where !allChannels.hasFocus { remote.press(.down) }
        remote.press(.select)
        sleep(2)

        // From now on the server accepts connections but sends nothing.
        XCTAssertTrue(url("http://localhost:8474/proxies/xtream/toxics", method: "POST",
                          body: #"{"name":"blackhole","type":"timeout","attributes":{"timeout":0}}"#))
        addTeardownBlock {
            var r = URLRequest(url: URL(string: "http://localhost:8474/proxies/xtream/toxics/blackhole")!)
            r.httpMethod = "DELETE"
            _ = try? await URLSession.shared.data(for: r)
        }

        remote.press(.right)
        remote.press(.select)
        let switched = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Switched to'")).firstMatch
        let failed = app.staticTexts["Can't play this"]
        XCTAssertTrue(switched.waitForExistence(timeout: 25), "tries the other decoder first")
        XCTAssertTrue(failed.waitForExistence(timeout: 40), "then shows an error rather than a blank screen")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'VPN'")).firstMatch.exists, "and says what to check")
        snapshot("12-StalledStream")
    }

    @discardableResult
    private func url(_ address: String, method: String = "GET", body: String? = nil) -> Bool {
        let done = expectation(description: address)
        final class Box: @unchecked Sendable { var ok = false }
        let box = Box()
        var r = URLRequest(url: URL(string: address)!)
        r.httpMethod = method
        r.httpBody = body?.data(using: .utf8)
        URLSession.shared.dataTask(with: r) { _, resp, _ in
            box.ok = ((resp as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 5)
        return box.ok
    }

    private func testServerIsUp() -> Bool {
        let done = expectation(description: "health")
        final class Box: @unchecked Sendable { var ok = false }
        let box = Box()
        // On a real Apple TV set TEST_RUNNER_TSES_TEST_SERVER to the Mac's address (localhost is the TV).
        let base = ProcessInfo.processInfo.environment["TSES_TEST_SERVER"] ?? "http://localhost:8080"
        URLSession.shared.dataTask(with: URL(string: base + "/health")!) { _, r, _ in
            box.ok = (r as? HTTPURLResponse)?.statusCode == 200
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 5)
        return box.ok
    }
}

/// Drives the Live TV category list with the remote for profiling (Instruments attached to the app).
/// Relaunches the app without any reset, so it runs against a real provider's catalogue. Skipped unless
/// TEST_RUNNER_TSES_PROBE=1 is passed to xcodebuild. Prints PROBE ready, then waits 15 s for a profiler.
@MainActor
final class CategoryScrollProbe: XCTestCase {
    func testScrollCategories() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TSES_PROBE"] == "1", "Profiling probe only")
        let remote = XCUIRemote.shared
        let app = XCUIApplication()
        app.launch()
        func focused() -> String {
            let e = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
            return e.exists ? "\(e.elementType.rawValue) \(e.label)" : "none"
        }
        let liveTab = app.buttons["Live TV"]
        XCTAssertTrue(liveTab.waitForExistence(timeout: 20))
        sleep(3)
        for _ in 0..<3 { remote.press(.up) }
        for _ in 0..<6 where !liveTab.hasFocus { remote.press(.right) }
        for _ in 0..<6 where !liveTab.hasFocus { remote.press(.left) }
        if ProcessInfo.processInfo.environment["TSES_PROBE_LIST"] == "search" {
            // Live TV › Search: type one letter, time until categories show, then a second letter.
            remote.press(.select)
            sleep(2)
            remote.press(.down)
            let searchButton = app.buttons["Search"]
            for _ in 0..<4 where !searchButton.hasFocus { remote.press(.left) }
            for _ in 0..<4 where !searchButton.hasFocus { remote.press(.up) }
            remote.press(.select)
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            print("PROBE ready")
            sleep(15)
            for text in ["u", "k"] {
                let t = Date()
                app.typeText(text)
                let cat = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Category:'")).firstMatch
                let ok = cat.waitForExistence(timeout: 30)
                print("PROBE typed \(text): categories after \(String(format: "%.2f", Date().timeIntervalSince(t))) s ok=\(ok)")
            }
            shot("probe-search")
            return
        }
        if ProcessInfo.processInfo.environment["TSES_PROBE_LIST"] == "tabs" {
            // Move along the tab bar, timing each press: a slow one means that tab's screen held up the remote.
            let home = app.buttons["Home"]
            for _ in 0..<4 where !home.hasFocus { remote.press(.left) }
            print("PROBE home focused: \(home.hasFocus)")
            print("PROBE ready")
            sleep(15)
            let names = ["Live TV", "Films", "Series", "Library", "Settings"]
            for round in 1...2 {
                for n in names {
                    let t = Date(); remote.press(.right)
                    // Waiting for the tab to take focus is what a person waits for.
                    let ok = app.buttons[n].waitForExistence(timeout: 5) && waitFocus(app.buttons[n])
                    print("PROBE r\(round) right -> \(n) \(String(format: "%.2f", Date().timeIntervalSince(t))) ok=\(ok)")
                }
                for n in names.reversed().dropFirst() + ["Home"] {
                    let t = Date(); remote.press(.left)
                    let ok = app.buttons[n].waitForExistence(timeout: 5) && waitFocus(app.buttons[n])
                    print("PROBE r\(round) left -> \(n) \(String(format: "%.2f", Date().timeIntervalSince(t))) ok=\(ok)")
                }
            }
            return
        }
        remote.press(.select)
        sleep(2)
        remote.press(.down)
        let favs = app.buttons["★ Favourites"]
        for _ in 0..<4 where !favs.hasFocus { remote.press(.left) }
        if ProcessInfo.processInfo.environment["TSES_PROBE_LIST"] == "channels" {
            // Open All channels, then move right: focus should land on the first channel.
            remote.press(.down)
            remote.press(.select)
            sleep(2)
            remote.press(.right)
            sleep(1)
            print("PROBE after right: \(focused())")
        }
        print("PROBE focus start: \(focused())")
        shot("probe-start")
        print("PROBE ready")
        sleep(15)
        let start = Date()
        for _ in 0..<80 { remote.press(.down) }
        print("PROBE down80 \(Date().timeIntervalSince(start))")
        shot("probe-after-down")
        sleep(1)
        let up = Date()
        for _ in 0..<80 { remote.press(.up) }
        print("PROBE up80 \(Date().timeIntervalSince(up))")
    }

    private func waitFocus(_ e: XCUIElement) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline { if e.hasFocus { return true } }
        return false
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
