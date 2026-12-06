"""API contract tests for the TSE-S IPTV test server.

Run against a running server:  BASE_URL=http://localhost:8080 python3 -m unittest discover -s tests -v
They check what the app relies on: login, every player_api action, stream URLs, Range requests,
catch-up, the guide and the connection limit.
"""
import base64
import json
import os
import time
import unittest
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

BASE = os.environ.get("BASE_URL", "http://localhost:8080").rstrip("/")
USER, PASS = os.environ.get("XTREAM_USER", "demo"), os.environ.get("XTREAM_PASS", "demo")


def get(path, headers=None, read=True, limit=None):
    req = urllib.request.Request(BASE + path, headers=headers or {})
    resp = urllib.request.urlopen(req, timeout=20)
    body = resp.read(limit) if read else b""
    if limit is not None:
        resp.close()
    return resp, body


def api(action=None, **params):
    q = "username=%s&password=%s" % (USER, PASS)
    if action:
        q += "&action=" + action
    for k, v in params.items():
        q += "&%s=%s" % (k, v)
    _, body = get("/player_api.php?" + q)
    return json.loads(body)


def wait_for_server(seconds=60):
    deadline = time.time() + seconds
    while time.time() < deadline:
        try:
            get("/health")
            return
        except Exception:
            time.sleep(1)
    raise RuntimeError("Test server not reachable at " + BASE)


class ContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        wait_for_server()

    # Login and account

    def test_login(self):
        data = api()
        info = data["user_info"]
        self.assertEqual(info["auth"], 1)
        self.assertEqual(info["status"], "Active")
        self.assertIn("m3u8", info["allowed_output_formats"])
        self.assertTrue(int(info["max_connections"]) >= 1)
        self.assertIn("timezone", data["server_info"])

    def test_bad_login(self):
        _, body = get("/player_api.php?username=demo&password=wrong")
        self.assertEqual(json.loads(body)["user_info"]["auth"], 0)

    def test_expired_account(self):
        _, body = get("/player_api.php?username=expired&password=expired")
        self.assertEqual(json.loads(body)["user_info"]["status"], "Expired")

    # Catalogue

    def test_categories(self):
        for action in ("get_live_categories", "get_vod_categories", "get_series_categories"):
            cats = api(action)
            self.assertTrue(len(cats) > 0, action)
            self.assertIn("category_id", cats[0])
            self.assertIn("category_name", cats[0])

    def test_live_streams_and_filter(self):
        streams = api("get_live_streams")
        self.assertTrue(len(streams) >= 4)
        s = streams[0]
        for key in ("stream_id", "name", "epg_channel_id", "tv_archive", "tv_archive_duration", "category_id"):
            self.assertIn(key, s)
        only = api("get_live_streams", category_id="2")
        self.assertTrue(all(x["category_id"] == "2" for x in only))
        self.assertTrue(0 < len(only) < len(streams))

    def test_vod(self):
        films = api("get_vod_streams")
        self.assertTrue(len(films) >= 6)
        self.assertIn("container_extension", films[0])
        info = api("get_vod_info", vod_id=films[0]["stream_id"])
        self.assertIn("plot", info["info"])
        self.assertEqual(info["movie_data"]["stream_id"], films[0]["stream_id"])

    def test_series(self):
        series = api("get_series")
        self.assertTrue(len(series) >= 1)
        info = api("get_series_info", series_id=series[0]["series_id"])
        self.assertIn("1", info["episodes"])
        ep = info["episodes"]["1"][0]
        for key in ("id", "episode_num", "container_extension", "season"):
            self.assertIn(key, ep)

    def test_artwork(self):
        """Posters, covers, backdrops and logos are linked and served as JPEGs."""
        urls = [api("get_live_streams")[0]["stream_icon"], api("get_vod_streams")[0]["stream_icon"],
                api("get_series")[0]["cover"]]
        info = api("get_vod_info", vod_id=api("get_vod_streams")[0]["stream_id"])["info"]
        urls += [info["movie_image"], info["backdrop_path"][0]]
        for url in urls:
            self.assertTrue(url.startswith(BASE + "/images/"), url)
            resp, body = get(url[len(BASE):])
            self.assertEqual(resp.headers["Content-Type"], "image/jpeg")
            self.assertEqual(body[:2], b"\xff\xd8")
        with self.assertRaises(urllib.error.HTTPError):
            get("/images/poster_999999.jpg")

    # EPG

    def test_short_epg_is_base64(self):
        listings = api("get_short_epg", stream_id=101, limit=2)["epg_listings"]
        self.assertEqual(len(listings), 2)
        title = base64.b64decode(listings[0]["title"]).decode()
        self.assertTrue(len(title) > 0)
        self.assertLessEqual(int(listings[0]["start_timestamp"]), int(time.time()) + 1800)

    def test_simple_data_table_marks_archive(self):
        listings = api("get_simple_data_table", stream_id=101)["epg_listings"]
        self.assertTrue(any(l["has_archive"] == 1 for l in listings))
        self.assertTrue(any(l["now_playing"] == 1 for l in listings))

    def test_xmltv(self):
        _, body = get("/xmltv.php?username=%s&password=%s" % (USER, PASS))
        root = ET.fromstring(body)
        self.assertTrue(len(root.findall("channel")) >= 4)
        self.assertTrue(len(root.findall("programme")) > 50)

    def test_m3u(self):
        _, body = get("/get.php?username=%s&password=%s&type=m3u_plus&output=ts" % (USER, PASS))
        text = body.decode()
        self.assertTrue(text.startswith("#EXTM3U"))
        self.assertIn('group-title="', text)
        self.assertIn("/live/%s/%s/101.ts" % (USER, PASS), text)

    # Streams

    def test_live_ts_streams_bytes(self):
        resp, body = get("/live/%s/%s/201.ts" % (USER, PASS), limit=188 * 20)
        self.assertEqual(resp.status, 200)
        self.assertEqual(body[0], 0x47, "MPEG-TS sync byte")

    def test_live_hls_playlist(self):
        resp, body = get("/live/%s/%s/101.m3u8" % (USER, PASS))
        text = body.decode()
        self.assertIn("#EXT-X-MEDIA-SEQUENCE", text)
        seg = [l for l in text.splitlines() if l.endswith(".ts")][0]
        resp, data = get(seg, limit=188)
        self.assertEqual(data[0], 0x47)

    def test_movie_range_requests(self):
        films = api("get_vod_streams")
        f = films[0]
        path = "/movie/%s/%s/%d.%s" % (USER, PASS, f["stream_id"], f["container_extension"])
        resp, _ = get(path, headers={"Range": "bytes=0-"}, limit=16)
        total = int(resp.headers["Content-Range"].split("/")[1])
        resp, body = get(path, headers={"Range": "bytes=100-199"})
        self.assertEqual(resp.status, 206)
        self.assertEqual(len(body), 100)
        self.assertEqual(resp.headers["Content-Range"], "bytes 100-199/%d" % total)
        resp, body = get(path, headers={"Range": "bytes=-50"})
        self.assertEqual(len(body), 50)
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            get(path, headers={"Range": "bytes=%d-" % (total + 10)})
        self.assertEqual(ctx.exception.code, 416)

    def test_episode_url(self):
        info = api("get_series_info", series_id=5001)
        ep = info["episodes"]["1"][0]
        resp, _ = get("/series/%s/%s/%s.%s" % (USER, PASS, ep["id"], ep["container_extension"]), limit=16)
        self.assertEqual(resp.status, 200)

    def test_catch_up(self):
        start = time.strftime("%Y-%m-%d:%H-%M", time.gmtime(time.time() - 3600))
        resp, body = get("/timeshift/%s/%s/1/%s/101.ts" % (USER, PASS, start), limit=188)
        self.assertEqual(resp.status, 200)
        self.assertEqual(body[0], 0x47)
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            get("/timeshift/%s/%s/1/%s/202.ts" % (USER, PASS, start), limit=188)
        self.assertEqual(ctx.exception.code, 404)

    def test_connection_limit(self):
        # "limited" has max_connections = 1: a second simultaneous stream is refused.
        first = urllib.request.urlopen(BASE + "/live/limited/limited/201.ts", timeout=20)
        try:
            first.read(188)
            with self.assertRaises(urllib.error.HTTPError) as ctx:
                urllib.request.urlopen(BASE + "/live/limited/limited/202.ts", timeout=20).read(188)
            self.assertEqual(ctx.exception.code, 403)
            _, body = get("/player_api.php?username=limited&password=limited")
            self.assertEqual(json.loads(body)["user_info"]["active_cons"], "1")
        finally:
            first.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
