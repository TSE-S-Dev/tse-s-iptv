import Foundation
import Testing
@testable import XtreamKit

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

func decodeList<T: Decodable & Sendable>(_ type: T.Type, _ name: String) throws -> [T] {
    try JSONDecoder().decode([Lenient<T>].self, from: fixture(name)).compactMap(\.value)
}

@Suite("FlexibleValue decoding")
struct FlexibleDecodingTests {
    @Test func numbersAsStringsAndEmptyStrings() throws {
        let streams = try decodeList(LiveStream.self, "panel_strings_live_streams.json")
        #expect(streams.map(\.id) == [9001, 9002, 9004], "entries without stream_id and non-objects are skipped")

        let a = streams[0]
        #expect(a.number == 1)
        #expect(a.categoryID == "7")
        #expect(a.hasArchive)
        #expect(a.archiveDurationDays == 5)
        #expect(a.epgChannelID == nil, "empty string means null")
        #expect(a.iconURL == nil)

        let b = streams[1]
        #expect(b.number == nil)
        #expect(!b.hasArchive)
        #expect(b.categoryID == nil)

        let c = streams[2]
        #expect(c.number == 4)
        #expect(c.categoryIDs == ["7", "8"], "comma-separated string becomes a list")
        #expect(c.hasArchive)
    }

    @Test func flexibleValueConversions() throws {
        let json = #"{"a":"12","b":12.0,"c":"","d":"1","e":"active","f":[],"g":"3.5"}"#
        let v = try JSONDecoder().decode(FlexibleValue.self, from: Data(json.utf8))
        #expect(v["a"]?.intValue == 12)
        #expect(v["b"]?.intValue == 12)
        #expect(v["b"]?.stringValue == "12")
        #expect(v["c"]?.stringValue == nil)
        #expect(v["d"]?.boolValue == true)
        #expect(v["e"]?.boolValue == true)
        #expect(v["f"]?.arrayValue?.isEmpty == true)
        #expect(v["g"]?.doubleValue == 3.5)
    }

    @Test(arguments: ["testserver_login.json", "panel_xui_login.json", "panel_legacy_login.json"])
    func loginAcrossPanels(file: String) throws {
        let r = try JSONDecoder().decode(LoginResponse.self, from: fixture(file))
        #expect(r.userInfo.isAuthenticated)
        #expect(r.userInfo.isActive)
        #expect(r.userInfo.maxConnections >= 1)
        #expect(r.serverInfo?.timezone != nil)
    }

    @Test func legacyPanelQuirks() throws {
        let r = try JSONDecoder().decode(LoginResponse.self, from: fixture("panel_legacy_login.json"))
        #expect(r.userInfo.allowedOutputFormats == ["m3u8", "ts", "rtmp"])
        #expect(r.userInfo.isTrial)
        #expect(r.userInfo.expiryDate == Date(timeIntervalSince1970: 1_893_456_000))
        #expect(r.serverInfo?.port == 80)
        #expect(r.serverInfo?.httpsPort == nil)
    }

    @Test func xuiPanelTypedValues() throws {
        let r = try JSONDecoder().decode(LoginResponse.self, from: fixture("panel_xui_login.json"))
        #expect(r.userInfo.expiryDate == nil)
        #expect(r.userInfo.activeConnections == 1)
        #expect(!r.userInfo.canPlayHLS, "only ts allowed")
        #expect(r.serverInfo?.httpsPort == 8443)
    }

    @Test func vodInfoWithEmptyArrays() throws {
        let info = try JSONDecoder().decode(VODInfo.self, from: fixture("panel_vod_info_empty.json"))
        #expect(info.details.plot == nil)
        #expect(info.stream == nil)
    }

    @Test func vodInfoFromTestServer() throws {
        let info = try JSONDecoder().decode(VODInfo.self, from: fixture("testserver_vod_info.json"))
        #expect(info.details.plot?.contains("HDR10") == true)
        #expect(info.stream?.id == 1003)
        #expect(info.stream?.containerExtension == "mp4")
    }

    @Test func seriesEpisodesAsDictionary() throws {
        let info = try JSONDecoder().decode(SeriesInfo.self, from: fixture("testserver_series_info.json"))
        #expect(info.seasons == [1, 2])
        #expect(info.episodesBySeason[1]?.count == 3)
        #expect(info.episodesBySeason[1]?.map(\.episodeNumber) == [1, 2, 3])
        #expect(info.episodesBySeason[2]?.first?.durationSeconds ?? 0 > 0)
    }

    @Test func seriesEpisodesAsNestedArrays() throws {
        let info = try JSONDecoder().decode(SeriesInfo.self, from: fixture("panel_series_nested_episodes.json"))
        #expect(info.seasons == [1, 2])
        #expect(info.episodesBySeason[1]?.map(\.id) == [77000, 77001], "sorted by episode number")
        #expect(info.episodesBySeason[1]?.first?.durationSeconds == 1500)
        #expect(info.details.backdropURL?.absoluteString == "http://img.example/b.jpg", "single string backdrop")
        #expect(info.details.rating == nil)
    }

    @Test func shortEPGBase64() throws {
        let r = try JSONDecoder().decode(EPGListingsResponse.self, from: fixture("testserver_short_epg.json"))
        #expect(r.listings.count == 2)
        #expect(!r.listings[0].title.isEmpty)
        #expect(!r.listings[0].title.hasSuffix("="), "decoded from Base64")
        #expect(r.listings[0].end > r.listings[0].start)
    }

    @Test func shortEPGPlainTextAndDateStrings() throws {
        let r = try JSONDecoder().decode(EPGListingsResponse.self, from: fixture("panel_short_epg_plain.json"))
        #expect(r.listings.count == 2, "entry without times dropped")
        #expect(r.listings[0].title == "Plain Text Title")
        #expect(r.listings[1].title == "News at Nine")
        #expect(r.listings[1].description == "The evening news.")
        #expect(r.listings[1].duration == 1800)
    }
}

@Suite("Credentials and URLs")
struct CredentialsTests {
    @Test func parsesTypedServer() throws {
        let c = try #require(XtreamCredentials(serverString: " example.com:8080/ ", username: "u", password: "p"))
        #expect(c.server.absoluteString == "http://example.com:8080")
        let https = try #require(XtreamCredentials(serverString: "https://secure.example/player_api.php?x=1", username: "u", password: "p"))
        #expect(https.server.absoluteString == "https://secure.example")
        #expect(https.isHTTPS)
        #expect(XtreamCredentials(serverString: "", username: "u", password: "p") == nil)
    }

    @Test func parsesM3ULink() throws {
        let c = try #require(XtreamCredentials(m3uLink: "http://host.example:2095/get.php?username=alice&password=s3cr%2Bt&type=m3u_plus&output=ts"))
        #expect(c.server.absoluteString == "http://host.example:2095")
        #expect(c.username == "alice")
        #expect(c.password == "s3cr+t")
        #expect(XtreamCredentials(m3uLink: "http://host.example/playlist.m3u") == nil)
    }

    @Test func streamURLs() throws {
        let c = XtreamCredentials(server: URL(string: "http://h.example:8080")!, username: "user", password: "p@ss/word")
        let b = StreamURLBuilder(credentials: c)
        #expect(b.live(streamID: 5, format: .hls).absoluteString == "http://h.example:8080/live/user/p@ss%2Fword/5.m3u8")
        #expect(b.live(streamID: 5, format: .ts).absoluteString.hasSuffix("/5.ts"))
        #expect(b.movie(streamID: 9, containerExtension: "mkv").absoluteString == "http://h.example:8080/movie/user/p@ss%2Fword/9.mkv")
        #expect(b.episode(id: 77, containerExtension: "mp4").path.hasPrefix("/series/user/"))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 20, minute: 30))!
        let url = b.catchUp(streamID: 3, start: start, durationMinutes: 45, serverTimeZone: TimeZone(identifier: "Europe/Berlin")!)
        #expect(url.absoluteString == "http://h.example:8080/timeshift/user/p@ss%2Fword/45/2026-12-04:21-30/3.ts")
    }

    @Test func liveFormatFollowsAccount() {
        let b = StreamURLBuilder(credentials: XtreamCredentials(server: URL(string: "http://h")!, username: "u", password: "p"))
        let tsOnly = UserInfo(username: "u", allowedOutputFormats: ["ts"])
        #expect(b.live(streamID: 1, userInfo: tsOnly).pathExtension == "ts")
        #expect(b.live(streamID: 1, userInfo: UserInfo(username: "u")).pathExtension == "m3u8")
    }

    @Test func apiURLCarriesAction() {
        let client = XtreamClient(credentials: XtreamCredentials(server: URL(string: "http://h:1")!, username: "u", password: "p"))
        let url = client.apiURL(action: "get_live_streams", ["category_id": "4"])
        #expect(url.absoluteString == "http://h:1/player_api.php?username=u&password=p&action=get_live_streams&category_id=4")
    }
}

@Suite("Playlists and guides")
struct ParserTests {
    @Test func m3uParsing() throws {
        let text = String(decoding: try fixture("sample.m3u"), as: UTF8.self)
        let entries = M3UParser.parse(text)
        #expect(entries.count == 4)
        #expect(entries[0].name == "News UK HD")
        #expect(entries[0].group == "News, Weather", "comma inside quotes is not the name separator")
        #expect(entries[0].tvgID == "news.uk")
        #expect(entries[0].logoURL?.host == "logo.example")
        #expect(entries[1].name == "Film, With Comma")
        #expect(entries[1].tvgID == nil)
        #expect(entries[2].group == "Radio")
        #expect(entries[3].name == "no-extinf.m3u8")
    }

    @Test func xmltvParsing() throws {
        let programmes = XMLTVParser.parse(data: try fixture("sample_xmltv.xml"))
        #expect(!programmes.isEmpty)
        #expect(programmes.allSatisfy { $0.end.timeIntervalSince($0.start) == 1800 })
        let filtered = XMLTVParser.parse(data: try fixture("sample_xmltv.xml"), channelIDs: ["nope"])
        #expect(filtered.isEmpty)
    }

    @Test func xmltvDates() throws {
        let d = try #require(XMLTVParser.date("20261204193000 +0100"))
        #expect(d == Date(timeIntervalSince1970: 1_796_409_000))
        #expect(XMLTVParser.date("202612041830") != nil, "seconds and offset optional")
        #expect(XMLTVParser.date("bad") == nil)
    }
}
