import XCTest

/// Touch-driven tests for the iPhone and iPad app. They sign in to the Docker test server on
/// http://localhost:8080 (`docker compose up` in testserver/); Debug builds pre-fill its demo login.
/// Screenshots are kept in the test results.
@MainActor
final class MobileUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--reset-for-ui-tests"]
        app.launch()
    }

    func testWelcomeExplainsThereIsNoContent() {
        XCTAssertTrue(app.staticTexts["Welcome to TSE\u{2011}S IPTV"].waitForExistence(timeout: 10))
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Bring your own provider"].waitForExistence(timeout: 5))
        app.buttons["I have a provider"].tap()
        XCTAssertTrue(app.staticTexts["Sign in to your provider"].waitForExistence(timeout: 5))
    }

    func testTourOfEveryScreen() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        signIn()
        sleep(3)  // artwork
        snapshot("1-Home")

        tab("Live TV")
        let firstChannel = app.buttons.matching(NSPredicate(format: "label CONTAINS 'TSE-S Clock'")).firstMatch
        if !firstChannel.waitForExistence(timeout: 5) {
            // Favourites is empty on a fresh sign-in: pick All channels.
            if app.buttons["Categories"].exists {
                app.buttons["Categories"].tap()
                app.buttons["All channels"].firstMatch.tap()
            } else {
                app.buttons["All channels"].firstMatch.tap()
            }
        }
        XCTAssertTrue(firstChannel.waitForExistence(timeout: 10))
        sleep(2)
        snapshot("2-LiveTV")

        firstChannel.tap()
        XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 20))
        sleep(3)
        snapshot("3-Player")
        // The controls hide after a few seconds: a tap brings them back.
        showControls()
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(close.exists)
        close.tap()

        tab("Films")
        sleep(3)
        snapshot("4-Films")
        let poster = app.buttons.matching(NSPredicate(format: "label CONTAINS 'H.264 + AAC'")).firstMatch
        if poster.waitForExistence(timeout: 5) {
            poster.tap()
            sleep(2)
            snapshot("5-FilmDetail")
            app.navigationBars.buttons.firstMatch.tap()
        }

        tab("Series")
        sleep(2)
        snapshot("6-Series")

        tab("Library")
        sleep(1)
        snapshot("7-Library")

        tab("Settings")
        sleep(1)
        snapshot("8-Settings")
    }

    /// Every Settings page opens with its content (on iPhone, Settings is a sheet from the gear button).
    func testSettingsPagesOpen() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        signIn()
        let pages: [(row: String, shows: String)] = [
            ("Profiles", "Add a provider"),
            ("Playback", "Hardware mode"),
            ("Interface", "EPG time offset"),
            ("Network", "Some providers block"),
            ("About", "Your channels, set free."),
        ]
        XCTAssertFalse(app.tabBars.firstMatch.buttons["More"].exists, "every tab fits the tab bar")
        tab("Settings")
        for page in pages {
            let row = app.buttons[page.row].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "\(page.row) row")
            row.tap()
            sleep(1)
            snapshot("Settings-\(page.row)")
            let content = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", page.shows))
            XCTAssertTrue(content.firstMatch.waitForExistence(timeout: 5), "\(page.row) page is blank")
            let back = app.navigationBars.buttons.matching(identifier: "BackButton")
            XCTAssertEqual(back.count, 1, "one navigation stack")
            back.firstMatch.tap()
        }
    }

    /// Record a channel for a few seconds, then play the recording from Library › Recordings.
    func testRecordingPlays() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        signIn()
        tab("Live TV")
        let channel = app.buttons.matching(NSPredicate(format: "label CONTAINS 'TSE-S Clock'")).firstMatch
        if !channel.waitForExistence(timeout: 5) {
            if app.buttons["Categories"].exists { app.buttons["Categories"].tap() }
            app.buttons["All channels"].firstMatch.tap()
        }
        XCTAssertTrue(channel.waitForExistence(timeout: 10))
        channel.tap()
        XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 20))

        showControls()
        let record = app.buttons["Record"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        sleep(15)
        showControls()
        let stop = app.buttons["Stop recording"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.tap()
        sleep(2)
        showControls()
        app.buttons["Close"].firstMatch.tap()

        tab("Library")
        let recordings = app.buttons["Recordings"].firstMatch
        if recordings.waitForExistence(timeout: 5) { recordings.tap() }
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS 'TSE-S Clock'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "the recording is listed")
        snapshot("Recordings")
        item.tap()
        sleep(10)
        snapshot("Recording playing")
        XCTAssertFalse(app.staticTexts["Can't play this"].exists, "the recording plays")
        showControls()
        let time = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:0[5-9]|0:1[0-9]'")).firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 5), "playback has moved on")
    }

    /// iPhone: the player opens full screen (landscape), zooms to fill, and the full-screen button turns it
    /// back. iPad turns only with the iPad, so there it zooms to fill when held in landscape.
    func testPlayerFullScreenAndZoom() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        XCUIDevice.shared.orientation = .portrait
        signIn()
        tab("Live TV")
        let channel = app.buttons.matching(NSPredicate(format: "label CONTAINS 'TSE-S Clock'")).firstMatch
        if !channel.waitForExistence(timeout: 5) {
            if app.buttons["Categories"].exists { app.buttons["Categories"].tap() }
            app.buttons["All channels"].firstMatch.tap()
        }
        XCTAssertTrue(channel.waitForExistence(timeout: 10))
        channel.tap()
        XCTAssertTrue(app.staticTexts["LIVE"].waitForExistence(timeout: 20))
        sleep(2)

        func landscape() -> Bool { let f = app.windows.firstMatch.frame; return f.width > f.height }
        if phone {
            XCTAssertTrue(landscape(), "the player opens in landscape")
        } else {
            showControls()
            XCTAssertFalse(app.buttons["Full screen"].exists || app.buttons["Exit full screen"].exists, "no full-screen button on iPad")
            XCUIDevice.shared.orientation = .landscapeLeft  // (the iPad's window frame reads portrait here)
            sleep(2)
        }
        showControls()
        if phone { XCTAssertTrue(app.buttons["Exit full screen"].waitForExistence(timeout: 5)) }
        let zoom = app.buttons["Zoom to fill"]
        XCTAssertTrue(zoom.waitForExistence(timeout: 5), "zoom shows in landscape")
        zoom.tap()
        XCTAssertTrue(app.buttons["Fit to screen"].waitForExistence(timeout: 3))
        sleep(1)
        snapshot("Player-zoomed")

        if phone {
            app.buttons["Exit full screen"].tap()
            sleep(2)
            XCTAssertFalse(landscape(), "back to portrait")
            showControls()
            XCTAssertTrue(app.buttons["Full screen"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Fit to screen"].exists, "no zoom in portrait")
            snapshot("Player-portrait")
            showControls()
            app.buttons["Full screen"].tap()
            sleep(2)
            XCTAssertTrue(landscape(), "full screen again")
            showControls()
            XCTAssertTrue(app.buttons["Fit to screen"].waitForExistence(timeout: 5), "zoom is remembered")
        }
        showControls()
        app.buttons["Fit to screen"].tap()  // leave it as it was
        showControls()
        app.buttons["Close"].firstMatch.tap()
        sleep(2)
        if phone {
            XCTAssertFalse(landscape(), "back in portrait after closing")
        } else {
            XCUIDevice.shared.orientation = .portrait
        }
    }

    /// A film with ten languages: Audio and Subtitles each open a page of their own, so the decoder choice
    /// (now for films too) and the other options stay in view.
    func testManyLanguagesAndFilmDecoder() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        signIn()
        playFilm("Ten Languages")
        sleep(6)
        XCTAssertFalse(app.staticTexts["Can't play this"].exists)
        showControls()
        app.buttons["Audio and subtitles"].tap()

        let audio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Audio,'")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Decoder for this film"].exists || app.otherElements["Decoder for this film"].exists
                      || app.descendants(matching: .any)["Decoder for this film"].exists, "films choose hardware or software")
        XCTAssertTrue(app.buttons["Hardware"].exists && app.buttons["Software"].exists)
        snapshot("Options")

        audio.tap()
        let italian = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Italian'")).firstMatch
        XCTAssertTrue(italian.waitForExistence(timeout: 5), "the audio page lists every language")
        snapshot("Audio page")
        italian.tap()
        sleep(1)
        XCTAssertTrue(italian.isSelected, "Italian chosen")
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subtitles,'")).firstMatch.tap()
        // (MKV subtitles aren't carried over to Apple's player yet: the page has Off only.)
        XCTAssertTrue(app.buttons["Off"].waitForExistence(timeout: 5), "the subtitles page opens")
        snapshot("Subtitles page")
    }

    /// 10-bit H.264 has no decoder on Apple's player. The full build switches to FFmpeg (software) and the
    /// picture plays; the App Store build explains why it's black.
    func testTenBitH264() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        signIn()
        playFilm("H.264 High 10")
        let switched = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Switched to software'")).firstMatch
        let explained = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'only the sound plays'")).firstMatch
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline && !switched.exists && !explained.exists { sleep(1) }
        if explained.exists {
            XCTAssertTrue(explained.label.contains("High 10"), "App Store build: names the codec")
            return
        }
        XCTAssertTrue(switched.exists, "full build: switches to software decoding")
        sleep(8)
        snapshot("High10-software")
        XCTAssertFalse(app.staticTexts["Can't play this"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        let time = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:(0[5-9]|[1-5][0-9])'")).firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 5), "playing on")
    }

    /// HEVC labelled hev1 in MP4 (as some 4K Dolby Vision films are): the app relabels it hvc1 on the way
    /// to Apple's player, so the picture shows.
    func testHev1FilmShowsPicture() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        signIn()
        playFilm("HEVC hev1")
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'only the sound plays'")).firstMatch
        XCTAssertFalse(message.waitForExistence(timeout: 15), "the picture shows")
        XCTAssertFalse(app.staticTexts["Can't play this"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        let options = app.buttons["Audio and subtitles"]
        XCTAssertTrue(options.waitForExistence(timeout: 3))
        options.tap()
        let stats = app.switches["Stats overlay"]
        if !stats.waitForExistence(timeout: 3) { app.staticTexts["Decoder for this film"].firstMatch.swipeUp() }
        XCTAssertTrue(stats.waitForExistence(timeout: 3))
        stats.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        sleep(1)
        app.buttons["Done"].tap()
        let entry = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sample entry'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertTrue(entry.label.contains("hvc1"), entry.label)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Decodable: yes'")).firstMatch.exists)
        let time = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:(0[5-9]|[1-5][0-9])'")).firstMatch
        snapshot("hev1-playing")
        print("STATSLINES " + app.staticTexts.allElementsBoundByIndex.map(\.label).filter { $0.contains(":") }.joined(separator: " | "))
        _ = time
    }

    /// Films Apple's player shows don't get the black-picture message.
    func testPlayableFilmsAreNotFlagged() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        for (n, film) in ["H.264 + AAC (720p)", "HEVC 10-bit", "HDR10 HEVC", "H.264 + AAC (MKV)"].enumerated() {
            if n > 0 { app.terminate(); app.launch() }
            signIn()
            playFilm(film)
            let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'only the sound plays'")).firstMatch
            XCTAssertFalse(message.waitForExistence(timeout: 15), "\(film) plays, so no message")
            XCTAssertFalse(app.staticTexts["Can't play this"].exists, film)
        }
    }

    /// The stats overlay shows the picture's details (for working out why a film plays black).
    func testStatsShowPictureDetails() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        signIn()
        playFilm("HDR10 HEVC")
        sleep(6)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()  // controls hid by now: bring them back
        let options = app.buttons["Audio and subtitles"]
        XCTAssertTrue(options.waitForExistence(timeout: 3))
        options.tap()
        let stats = app.switches["Stats overlay"]
        XCTAssertTrue(stats.waitForExistence(timeout: 5))
        stats.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()  // the switch itself, at the right
        sleep(1)
        app.buttons["Done"].tap()
        let level = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'tier, level'")).firstMatch
        XCTAssertTrue(level.waitForExistence(timeout: 5), "HEVC details in the stats")
        sleep(1)
        snapshot("Stats-details")
        print("STATSLINES " + app.staticTexts.allElementsBoundByIndex.map(\.label).filter {
            $0.contains(":") || $0.contains("tier") }.joined(separator: " | "))
    }

    /// Zoom to fill works with both engines: FFmpeg (MKV) and Apple's player (MP4). The screenshots are
    /// compared outside the test: zoomed, the black bars at the sides are gone.
    func testZoomFillsWithBothEngines() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        for (n, film) in ["H.264 + AAC (MKV)", "H.264 + AAC (720p)"].enumerated() {
            if n > 0 { app.terminate(); app.launch() }
            signIn()
            playFilm(film)
            sleep(6)
            snapshot("Zoom-fit-\(n)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            let zoom = app.buttons["Zoom to fill"]
            XCTAssertTrue(zoom.waitForExistence(timeout: 3), film)
            zoom.tap()
            XCTAssertTrue(app.buttons["Fit to screen"].waitForExistence(timeout: 3))
            sleep(7)  // the controls fade
            snapshot("Zoom-fill-\(n)")
        }
    }

    /// Continue Watching: a film stopped part-way shows on Home; long-press removes one, Clear empties the row.
    func testClearContinueWatching() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        signIn()
        let row = app.staticTexts["Continue Watching"]
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Three Minutes'")).firstMatch

        func watchPartWay() {
            playFilm("Three Minutes")
            sleep(4)
            // Skip ahead past 30 s, the least Continue Watching keeps.
            let forward = app.buttons["Forward"]
            let past30 = app.staticTexts.matching(NSPredicate(format: "label MATCHES '0:[3-5][0-9]|1:[0-9]{2}'")).firstMatch
            for _ in 0..<8 where !past30.exists {
                showControls()
                if forward.waitForExistence(timeout: 1), forward.isHittable { forward.tap() }
            }
            showControls()
            XCTAssertTrue(past30.waitForExistence(timeout: 3), "skipped past 30 s")
            sleep(2)
            showControls()
            app.buttons["Close"].firstMatch.tap()
            sleep(2)
            if app.navigationBars.buttons["BackButton"].exists { app.navigationBars.buttons["BackButton"].tap() }
            tab("Home")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "stopped part-way: on Continue Watching")
            XCTAssertTrue(card.waitForExistence(timeout: 3))
        }

        watchPartWay()
        snapshot("ContinueWatching")
        card.press(forDuration: 1.2)
        let remove = app.buttons["Remove from Continue Watching"]
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        remove.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3), "removed")

        watchPartWay()
        app.buttons["Clear"].firstMatch.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Clear'")).element(boundBy: 1)
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        snapshot("Clear-confirm")
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3), "cleared")
    }

    /// Downloading a film: its Download button shows progress, then "Downloaded". The `slow` test login
    /// downloads at 8 MB/s, so the 150 MB film takes about 20 seconds.
    func testDownloadShowsProgress() throws {
        try XCTSkipUnless(testServerIsUp(), "Start the Docker test server to run this test")
        app.terminate()
        app.launchEnvironment["TSES_TEST_USER"] = "slow"
        app.launch()
        signIn()
        openFilm("Three Minutes")
        let download = app.buttons["download"]
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        XCTAssertEqual(download.label, "Download")
        download.tap()

        let progress = app.buttons.matching(NSPredicate(format: "identifier == 'download' AND label MATCHES 'Downloading [0-9]+%'")).firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 15), "shows the percentage, got \(download.label)")
        sleep(3)
        snapshot("Download-progress")
        let first = Int(progress.label.filter(\.isNumber)) ?? 0
        sleep(3)
        let later = Int(app.buttons["download"].label.filter(\.isNumber)) ?? 100
        XCTAssertGreaterThan(later, first, "the percentage goes up")

        let done = app.buttons.matching(NSPredicate(format: "identifier == 'download' AND label == 'Downloaded'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 60), "finishes")
        snapshot("Download-done")
    }

    // MARK: Helpers

    /// Films › drag along the row to the film whose title contains `name`, open it and press Play.
    private func playFilm(_ name: String) {
        openFilm(name)
        let play = app.buttons.matching(NSPredicate(format: "label == 'Play' OR label BEGINSWITH 'Resume'")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
    }

    private func openFilm(_ name: String) {
        tab("Films")
        let poster = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        let row = app.staticTexts["Decoder Test Matrix"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        func onScreen() -> Bool {
            poster.exists && app.windows.firstMatch.frame.contains(CGPoint(x: poster.frame.midX, y: poster.frame.midY))
        }
        // The posters sit just under the row's title; the row may already be scrolled along.
        let y = (row.frame.maxY + 90) / app.windows.firstMatch.frame.height
        for _ in 0..<8 where !onScreen() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: y))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: y)))
            sleep(1)
        }
        XCTAssertTrue(onScreen(), name)
        poster.tap()
    }

    /// The player's controls show when it opens and hide after a few seconds; a tap toggles them. The test
    /// can take a moment to see them, so wait before tapping (a tap while they're up would hide them).
    private func showControls() {
        let close = app.buttons["Close"].firstMatch
        for _ in 0..<3 {
            if close.waitForExistence(timeout: 2) { return }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        }
    }

    private func signIn() {
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 10))
        app.buttons["Continue"].tap()
        app.buttons["I have a provider"].tap()
        let signIn = app.buttons["Sign In"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 5))
        signIn.tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 30) || app.buttons["Home"].waitForExistence(timeout: 5))
    }

    /// Tabs beyond the fifth are under More on iPhone.
    private func tab(_ name: String) {
        let bar = app.tabBars.firstMatch
        if name == "Settings", !bar.buttons[name].exists, app.navigationBars.buttons["Settings"].exists {
            app.navigationBars.buttons["Settings"].firstMatch.tap()  // iPhone: Settings is a sheet
        } else if bar.buttons[name].exists {
            bar.buttons[name].tap()
        } else if bar.buttons["More"].exists {
            bar.buttons["More"].tap()
            app.cells.staticTexts[name].firstMatch.tap()
        } else {
            app.buttons[name].firstMatch.tap()
        }
    }

    private func snapshot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func testServerIsUp() -> Bool {
        guard let url = URL(string: "http://localhost:8080/health") else { return false }
        let done = expectation(description: "health")
        var ok = false
        URLSession.shared.dataTask(with: url) { _, response, _ in
            ok = (response as? HTTPURLResponse)?.statusCode == 200
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 5)
        return ok
    }
}
