"""TSE-S IPTV Xtream Codes test server.

An Xtream-compatible provider filled with free, legal test content, for developers, the automated
tests and App Review. Standard library only (runs on Python 3.9+).

Endpoints: player_api.php (login and every action the app uses), xmltv.php, get.php,
/live/U/P/{id}.ts|.m3u8, /hls/..., /movie/U/P/{id}.{ext}, /series/U/P/{id}.{ext},
/timeshift/U/P/{minutes}/{YYYY-MM-DD:HH-MM}/{id}.ts, /images/{poster|cover|backdrop|logo}_{id}.jpg, /health.

Configuration (environment):
  MEDIA_DIR        default /media
  PORT             default 8080
  XTREAM_USERS     "demo:demo:4,limited:limited:1,expired:expired:1:Expired,slow:slow:4" (user:pass:max_connections[:status])
  SLOW_USERS       "slow": these logins get films and episodes at SLOW_RATE bytes a second, so the app's
                   download progress can be seen and tested (default 8 MB/s)
  TIMEZONE         server_info.timezone, default Europe/London
  TRUST_PROXY      "1" behind a reverse proxy (the App Review deployment): take the public scheme and
                   host from X-Forwarded-Proto and X-Forwarded-Host
"""
import base64
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, urlparse
from xml.sax.saxutils import escape

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from server import art  # noqa: E402
from server import catalog as cat  # noqa: E402

MEDIA_DIR = os.environ.get("MEDIA_DIR", "/media")
PORT = int(os.environ.get("PORT", "8080"))
TRUST_PROXY = os.environ.get("TRUST_PROXY") == "1"
TIMEZONE = os.environ.get("TIMEZONE", "Europe/London")
FFMPEG = shutil.which("ffmpeg")
HLS_SEGMENT_SECONDS = 6
HLS_WINDOW = 5
FONT = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"


def parse_users(spec):
    users = {}
    for part in spec.split(","):
        bits = part.strip().split(":")
        if len(bits) < 2:
            continue
        users[bits[0]] = {"password": bits[1], "max": int(bits[2]) if len(bits) > 2 else 1,
                          "status": bits[3] if len(bits) > 3 else "Active"}
    return users


USERS = parse_users(os.environ.get("XTREAM_USERS", "demo:demo:4,limited:limited:1,expired:expired:1:Expired,slow:slow:4"))
SLOW_USERS = set(u for u in os.environ.get("SLOW_USERS", "slow").split(",") if u)
SLOW_RATE = int(os.environ.get("SLOW_RATE", str(8 * 1024 * 1024)))
CREATED = int(time.time()) - 30 * 86400


def load_catalog():
    path = os.path.join(MEDIA_DIR, "catalog.json")
    if os.path.exists(path):
        with open(path) as fh:
            return json.load(fh)
    return cat.build(MEDIA_DIR)


CATALOG = load_catalog()
LIVE = {c["stream_id"]: c for c in CATALOG["live"]}
FILMS = {f["stream_id"]: f for f in CATALOG["films"]}


# ---------------------------------------------------------------------------------------------
# Connection tracking (max_connections)

class Connections:
    def __init__(self):
        self.lock = threading.Lock()
        self.streams = {}      # user -> {conn_id}
        self.hls = {}          # user -> {client_key: last_seen}

    def active(self, user):
        with self.lock:
            now = time.time()
            hls = {k: t for k, t in self.hls.get(user, {}).items() if now - t < 20}
            self.hls[user] = hls
            return len(self.streams.get(user, set())) + len(hls)

    def open(self, user, limit):
        if self.active(user) >= limit:
            return None
        cid = uuid.uuid4().hex
        with self.lock:
            self.streams.setdefault(user, set()).add(cid)
        return cid

    def close(self, user, cid):
        with self.lock:
            self.streams.get(user, set()).discard(cid)

    def touch_hls(self, user, key, limit):
        with self.lock:
            sessions = self.hls.setdefault(user, {})
            known = key in sessions
        if not known and self.active(user) >= limit:
            return False
        with self.lock:
            self.hls.setdefault(user, {})[key] = time.time()
        return True


CONNECTIONS = Connections()


# ---------------------------------------------------------------------------------------------
# EPG: 30-minute programmes from 24 hours ago to 24 hours ahead, deterministic per channel.

TITLES = ["Morning Signal", "The Test Card Hour", "Colour Bars Live", "Pattern Recognition", "Clockwatch",
          "Night Owl Noise", "Frame Rate Friday", "The Deinterlacers", "Bitrate Business", "Pixel Perfect",
          "Sync & Sound", "Lip Sync Today", "Chroma Key Club", "Keyframe Kitchen"]


def programmes(channel, start=None, end=None):
    now = int(time.time())
    base = now - now % 1800
    start = start if start is not None else base - 24 * 3600
    end = end if end is not None else base + 24 * 3600
    out = []
    t = start - start % 1800
    seed = int(hashlib.md5(channel["epg_channel_id"].encode()).hexdigest()[:6], 16)
    while t < end:
        idx = (t // 1800 + seed) % len(TITLES)
        title = TITLES[idx]
        out.append({
            "start": t, "stop": t + 1800, "title": title,
            "description": "%s on %s. Generated guide data for testing now/next, the guide grid and catch-up."
                           % (title, channel["name"]),
            "has_archive": 1 if channel.get("tv_archive") and t + 1800 <= now
                                and now - t < channel.get("tv_archive_duration", 0) * 86400 else 0,
        })
        t += 1800
    return out


def b64(s):
    return base64.b64encode(s.encode("utf-8")).decode("ascii")


def fmt_local(ts):
    return dt.datetime.utcfromtimestamp(ts).strftime("%Y-%m-%d %H:%M:%S")


def epg_entry(channel, p, now):
    return {
        "id": str(p["start"]), "epg_id": "1", "title": b64(p["title"]), "lang": "en",
        "start": fmt_local(p["start"]), "end": fmt_local(p["stop"]),
        "description": b64(p["description"]), "channel_id": channel["epg_channel_id"],
        "start_timestamp": str(p["start"]), "stop_timestamp": str(p["stop"]),
        "now_playing": 1 if p["start"] <= now < p["stop"] else 0, "has_archive": p["has_archive"],
    }


# ---------------------------------------------------------------------------------------------

class Handler(BaseHTTPRequestHandler):
    server_version = "TSESTestServer/1.0"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        if os.environ.get("QUIET") != "1":
            sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    # -- helpers --

    def public_origin(self):
        """(scheme, host[:port]) the client used, honouring X-Forwarded-* only when TRUST_PROXY=1."""
        scheme, host = "http", self.headers.get("Host") or "localhost:%d" % PORT
        if TRUST_PROXY:
            scheme = (self.headers.get("X-Forwarded-Proto") or scheme).split(",")[0].strip()
            host = (self.headers.get("X-Forwarded-Host") or host).split(",")[0].strip()
        return scheme, host

    def base_url(self):
        return "%s://%s" % self.public_origin()

    def send_json(self, obj, status=200):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def send_text(self, text, ctype="text/plain", status=200, extra=None):
        body = text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def auth(self, user, password):
        u = USERS.get(user)
        return u if u and u["password"] == password else None

    # -- routing --

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        url = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        path = url.path
        try:
            if path in ("/health", "/healthz"):
                return self.send_json({"ok": True, "ffmpeg": bool(FFMPEG)})
            if path == "/player_api.php":
                return self.player_api(q)
            if path == "/xmltv.php":
                return self.xmltv(q)
            if path == "/get.php":
                return self.m3u(q)
            m = re.match(r"^/live/([^/]+)/([^/]+)/(\d+)\.(ts|m3u8)$", path)
            if m:
                return self.live(m.group(1), m.group(2), int(m.group(3)), m.group(4))
            m = re.match(r"^/hls/([^/]+)/([^/]+)/(\d+)/(\d+)\.ts$", path)
            if m:
                return self.hls_segment(m.group(1), m.group(2), int(m.group(3)), int(m.group(4)))
            m = re.match(r"^/(movie|series)/([^/]+)/([^/]+)/(\d+)\.(\w+)$", path)
            if m:
                return self.vod(m.group(1), m.group(2), m.group(3), int(m.group(4)))
            m = re.match(r"^/timeshift/([^/]+)/([^/]+)/(\d+)/(\d{4}-\d{2}-\d{2}:\d{2}-\d{2})/(\d+)\.ts$", path)
            if m:
                return self.timeshift(m.group(1), m.group(2), int(m.group(3)), m.group(4), int(m.group(5)))
            m = re.match(r"^/images/([a-z]+_\d+\.jpg)$", path)
            if m:
                return self.image(m.group(1))
            if path == "/":
                return self.send_text("TSE-S IPTV test server. Log in with demo / demo.\n")
            self.send_text("Not found\n", status=404)
        except (BrokenPipeError, ConnectionResetError):
            pass

    # -- artwork (made by server/art.py; linked only when the file exists) --

    def art_url(self, kind, ident):
        name = art.art_name(kind, ident)
        path = os.path.join(MEDIA_DIR, "art", name)
        if not os.path.exists(path):
            return ""
        # ?v= changes when the artwork is remade, so apps don't keep showing a cached old image.
        return "%s/images/%s?v=%d" % (self.base_url(), name, int(os.path.getmtime(path)))

    def image(self, name):
        path = os.path.join(MEDIA_DIR, "art", name)
        if not os.path.exists(path):
            return self.send_text("Not found\n", status=404)
        return self.serve_file(path, "image/jpeg")

    # -- player_api.php --

    def player_api(self, q):
        user = self.auth(q.get("username", ""), q.get("password", ""))
        if not user:
            return self.send_json({"user_info": {"auth": 0}})
        name = q["username"]
        action = q.get("action")
        if action is None:
            return self.send_json(self.login_payload(name, user))
        if user["status"] != "Active":
            return self.send_json([])
        cid = q.get("category_id")
        if action == "get_live_categories":
            return self.send_json(cat.LIVE_CATEGORIES)
        if action == "get_vod_categories":
            return self.send_json(cat.VOD_CATEGORIES)
        if action == "get_series_categories":
            return self.send_json(cat.SERIES_CATEGORIES)
        if action == "get_live_streams":
            return self.send_json([self.live_json(c) for c in CATALOG["live"] if not cid or c["category_id"] == cid])
        if action == "get_vod_streams":
            return self.send_json([self.film_json(f) for f in CATALOG["films"]
                                   if (f["available"] or not f.get("optional")) and (not cid or f["category_id"] == cid)])
        if action == "get_vod_info":
            f = FILMS.get(int(q.get("vod_id", "0") or 0))
            if not f:
                return self.send_json({"info": [], "movie_data": []})
            return self.send_json({
                "info": {"movie_image": self.art_url("poster", f["stream_id"]), "plot": f["plot"], "cast": "Test Pattern, Colour Bars",
                         "director": "FFmpeg", "genre": "Test", "releasedate": "2026-12-04", "rating": f["rating"],
                         "duration_secs": f.get("duration_secs", 0), "duration": time.strftime("%H:%M:%S", time.gmtime(f.get("duration_secs", 0))),
                         "video": {"codec_name": f["video"]}, "audio": {"codec_name": f["audio"]},
                         "backdrop_path": [u for u in [self.art_url("backdrop", f["stream_id"])] if u], "youtube_trailer": ""},
                "movie_data": self.film_json(f),
            })
        if action == "get_series":
            return self.send_json([self.series_json(s) for s in cat.SERIES if not cid or s["category_id"] == cid])
        if action == "get_series_info":
            sid = int(q.get("series_id", "0") or 0)
            s = next((x for x in cat.SERIES if x["series_id"] == sid), None)
            if not s:
                return self.send_json({"seasons": [], "info": [], "episodes": []})
            episodes = {}
            for season, count in s["seasons"].items():
                eps = []
                for e in range(1, count + 1):
                    eid = cat.episode_id(sid, season, e)
                    meta = CATALOG["episodes"].get(str(eid), {})
                    eps.append({"id": str(eid), "episode_num": e, "title": "Episode %d: Pattern %d" % (e, eid % 97),
                                "container_extension": "mp4", "season": season, "added": str(CREATED),
                                "info": {"plot": "Season %d, episode %d of the generated test series." % (season, e),
                                         "duration_secs": meta.get("duration_secs", 0), "movie_image": ""}})
                episodes[str(season)] = eps
            return self.send_json({
                "seasons": [{"season_number": n, "name": "Season %d" % n, "episode_count": str(c)} for n, c in s["seasons"].items()],
                "info": {"name": s["name"], "cover": self.art_url("cover", s["series_id"]), "plot": s["plot"], "cast": "Bars, Tone",
                         "director": "FFmpeg", "genre": "Test", "releaseDate": "2026-12-04", "rating": s["rating"],
                         "backdrop_path": [u for u in [self.art_url("backdrop", s["series_id"])] if u]},
                "episodes": episodes,
            })
        if action in ("get_short_epg", "get_simple_data_table"):
            c = LIVE.get(int(q.get("stream_id", "0") or 0))
            if not c:
                return self.send_json({"epg_listings": []})
            now = int(time.time())
            plist = programmes(c)
            if action == "get_short_epg":
                limit = int(q.get("limit", "4") or 4)
                plist = [p for p in plist if p["stop"] > now][:limit]
            return self.send_json({"epg_listings": [epg_entry(c, p, now) for p in plist]})
        return self.send_json([])

    def login_payload(self, name, user):
        scheme, origin = self.public_origin()
        host, _, port = origin.partition(":")
        port = port or ("443" if scheme == "https" else "80")
        return {
            "user_info": {
                "username": name, "password": user["password"], "message": "TSE-S IPTV test server",
                "auth": 1, "status": user["status"],
                "exp_date": str(int(time.time()) + 365 * 86400) if user["status"] == "Active" else str(int(time.time()) - 86400),
                "is_trial": "0", "active_cons": str(CONNECTIONS.active(name)), "created_at": str(CREATED),
                "max_connections": str(user["max"]), "allowed_output_formats": ["m3u8", "ts"],
            },
            "server_info": {
                "url": host, "port": "" if scheme == "https" else port,
                "https_port": port if scheme == "https" else "", "server_protocol": scheme, "rtmp_port": "",
                "timezone": TIMEZONE, "timestamp_now": int(time.time()),
                "time_now": dt.datetime.utcnow().strftime("%Y-%m-%d %H:%M:%S"),
            },
        }

    def live_json(self, c):
        return {"num": c["num"], "name": c["name"], "stream_type": "live", "stream_id": c["stream_id"],
                "stream_icon": self.art_url("logo", c["stream_id"]), "epg_channel_id": c["epg_channel_id"], "added": str(CREATED),
                "category_id": c["category_id"], "category_ids": [int(c["category_id"])], "custom_sid": "",
                "tv_archive": c["tv_archive"], "direct_source": "", "tv_archive_duration": c["tv_archive_duration"]}

    def film_json(self, f):
        return {"num": f["stream_id"] - 1000, "name": f["name"], "stream_type": "movie", "stream_id": f["stream_id"],
                "stream_icon": self.art_url("poster", f["stream_id"]), "rating": f["rating"], "rating_5based": round(float(f["rating"]) / 2, 1),
                "added": str(CREATED + f["stream_id"]), "category_id": f["category_id"],
                "container_extension": f["ext"], "custom_sid": "", "direct_source": ""}

    def series_json(self, s):
        return {"num": 1, "name": s["name"], "series_id": s["series_id"], "cover": self.art_url("cover", s["series_id"]), "plot": s["plot"],
                "cast": "Bars, Tone", "director": "FFmpeg", "genre": "Test", "releaseDate": "2026-12-04",
                "last_modified": str(CREATED), "rating": s["rating"], "rating_5based": float(s["rating"]) / 2,
                "backdrop_path": [u for u in [self.art_url("backdrop", s["series_id"])] if u], "youtube_trailer": "", "episode_run_time": "1", "category_id": s["category_id"]}

    # -- xmltv.php and get.php --

    def xmltv(self, q):
        if not self.auth(q.get("username", ""), q.get("password", "")):
            return self.send_text("Unauthorised\n", status=401)
        lines = ['<?xml version="1.0" encoding="UTF-8"?>', '<tv generator-info-name="TSE-S IPTV test server">']
        for c in CATALOG["live"]:
            lines.append('  <channel id="%s"><display-name>%s</display-name></channel>'
                         % (escape(c["epg_channel_id"]), escape(c["name"])))
        for c in CATALOG["live"]:
            for p in programmes(c):
                lines.append('  <programme start="%s +0000" stop="%s +0000" channel="%s"><title lang="en">%s</title><desc lang="en">%s</desc></programme>'
                             % (dt.datetime.utcfromtimestamp(p["start"]).strftime("%Y%m%d%H%M%S"),
                                dt.datetime.utcfromtimestamp(p["stop"]).strftime("%Y%m%d%H%M%S"),
                                escape(c["epg_channel_id"]), escape(p["title"]), escape(p["description"])))
        lines.append("</tv>")
        self.send_text("\n".join(lines) + "\n", ctype="application/xml")

    def m3u(self, q):
        name, password = q.get("username", ""), q.get("password", "")
        if not self.auth(name, password):
            return self.send_text("Unauthorised\n", status=401)
        ext = "m3u8" if q.get("output") in ("hls", "m3u8") else "ts"
        base = self.base_url()
        u, p = quote(name), quote(password)
        out = ["#EXTM3U"]
        cats = {c["category_id"]: c["category_name"] for c in cat.LIVE_CATEGORIES}
        for c in CATALOG["live"]:
            out.append('#EXTINF:-1 tvg-id="%s" tvg-name="%s" tvg-logo="%s" group-title="%s",%s'
                       % (c["epg_channel_id"], c["name"], self.art_url("logo", c["stream_id"]), cats.get(c["category_id"], ""), c["name"]))
            out.append("%s/live/%s/%s/%d.%s" % (base, u, p, c["stream_id"], ext))
        vcats = {c["category_id"]: c["category_name"] for c in cat.VOD_CATEGORIES}
        for f in CATALOG["films"]:
            if not f["available"] and f.get("optional"):
                continue
            out.append('#EXTINF:-1 tvg-id="" tvg-name="%s" tvg-logo="%s" group-title="%s",%s'
                       % (f["name"], self.art_url("poster", f["stream_id"]), vcats.get(f["category_id"], ""), f["name"]))
            out.append("%s/movie/%s/%s/%d.%s" % (base, u, p, f["stream_id"], f["ext"]))
        self.send_text("\n".join(out) + "\n", ctype="audio/x-mpegurl",
                       extra={"Content-Disposition": 'attachment; filename="playlist.m3u"'})

    # -- live --

    def live(self, name, password, sid, ext):
        user = self.auth(name, password)
        if not user or user["status"] != "Active":
            return self.send_text("Unauthorised\n", status=401)
        c = LIVE.get(sid)
        if not c:
            return self.send_text("No such channel\n", status=404)
        if ext == "m3u8":
            return self.live_playlist(name, password, user, c)
        cid = CONNECTIONS.open(name, user["max"])
        if not cid:
            return self.send_text("Maximum connections reached\n", status=403)
        try:
            self.stream_ts(c)
        finally:
            CONNECTIONS.close(name, cid)

    def live_playlist(self, name, password, user, c):
        hls_dir = os.path.join(MEDIA_DIR, "hls", c["hls"] or "")
        if not c["hls"] or not os.path.isdir(hls_dir):
            return self.send_text("HLS not available for this channel\n", status=404)
        if not CONNECTIONS.touch_hls(name, "%s|%s" % (self.client_address[0], c["stream_id"]), user["max"]):
            return self.send_text("Maximum connections reached\n", status=403)
        segs = sorted(f for f in os.listdir(hls_dir) if f.endswith(".ts"))
        if not segs:
            return self.send_text("No segments\n", status=404)
        n = len(segs)
        seq = int(time.time()) // HLS_SEGMENT_SECONDS
        first = seq - HLS_WINDOW + 1
        lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:%d" % HLS_SEGMENT_SECONDS,
                 "#EXT-X-MEDIA-SEQUENCE:%d" % first, "#EXT-X-DISCONTINUITY-SEQUENCE:%d" % (first // n)]
        for s in range(first, seq + 1):
            if s % n == 0 and s != first:
                lines.append("#EXT-X-DISCONTINUITY")
            lines.append("#EXTINF:%d.000," % HLS_SEGMENT_SECONDS)
            lines.append("/hls/%s/%s/%d/%d.ts" % (quote(name), quote(password), c["stream_id"], s))
        self.send_text("\n".join(lines) + "\n", ctype="application/vnd.apple.mpegurl")

    def hls_segment(self, name, password, sid, seq):
        user = self.auth(name, password)
        c = LIVE.get(sid)
        if not user or not c or not c["hls"]:
            return self.send_text("Not found\n", status=404)
        hls_dir = os.path.join(MEDIA_DIR, "hls", c["hls"])
        segs = sorted(f for f in os.listdir(hls_dir) if f.endswith(".ts"))
        self.serve_file(os.path.join(hls_dir, segs[seq % len(segs)]), "video/mp2t")

    def ffmpeg_live_cmd(self, c, duration=None, realtime=True):
        cmd = [FFMPEG, "-hide_banner", "-loglevel", "error", "-nostdin"]
        if c["source"] == "generated":
            draw = ("drawtext=fontfile=%s:text='%s  %%{localtime\\:%%X}':x=40:y=40:fontsize=48:"
                    "fontcolor=white:box=1:boxcolor=black@0.6" % (FONT, c["name"].replace("'", ""))) if os.path.exists(FONT) else "null"
            cmd += ["-re", "-f", "lavfi", "-i", "%s=size=1280x720:rate=25" % c.get("pattern", "testsrc2"),
                    "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000",
                    "-vf", draw, "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-g", "50",
                    "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "96k"]
        else:
            if realtime:
                cmd += ["-re"]
            cmd += ["-stream_loop", "-1", "-i", os.path.join(MEDIA_DIR, "live", c["source"]), "-c", "copy"]
        if duration:
            cmd += ["-t", str(duration)]
        cmd += ["-f", "mpegts", "pipe:1"]
        return cmd

    def stream_ts(self, c, duration=None, realtime=True):
        self.send_response(200)
        self.send_header("Content-Type", "video/mp2t")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        if self.command == "HEAD":
            return
        if FFMPEG and (c["source"] == "generated" or os.path.exists(os.path.join(MEDIA_DIR, "live", c["source"]))):
            proc = subprocess.Popen(self.ffmpeg_live_cmd(c, duration, realtime), stdout=subprocess.PIPE)
            try:
                while True:
                    chunk = proc.stdout.read(64 * 1024)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                proc.kill()
                proc.wait()
            return
        # No FFmpeg: loop the raw file, roughly paced.
        path = os.path.join(MEDIA_DIR, "live", c["source"]) if c["source"] != "generated" else None
        if not path or not os.path.exists(path):
            return
        end = time.time() + duration if duration else None
        try:
            while end is None or time.time() < end:
                with open(path, "rb") as fh:
                    while True:
                        chunk = fh.read(188 * 512)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        if realtime:
                            time.sleep(0.05)
        except (BrokenPipeError, ConnectionResetError):
            pass

    # -- VOD, series and catch-up --

    def vod(self, kind, name, password, sid):
        user = self.auth(name, password)
        if not user or user["status"] != "Active":
            return self.send_text("Unauthorised\n", status=401)
        if kind == "movie":
            f = FILMS.get(sid)
            path = os.path.join(MEDIA_DIR, "vod", f["file"]) if f else None
        else:
            series_id, rest = divmod(sid, 100)
            season, episode = divmod(rest, 10)
            path = os.path.join(MEDIA_DIR, "vod", cat.episode_file(series_id, season, episode))
        if not path or not os.path.exists(path):
            return self.send_text("Not found\n", status=404)
        cid = CONNECTIONS.open(name, user["max"])
        if not cid:
            return self.send_text("Maximum connections reached\n", status=403)
        try:
            ext = path.rsplit(".", 1)[-1]
            ctype = {"mp4": "video/mp4", "mkv": "video/x-matroska", "ts": "video/mp2t"}.get(ext, "application/octet-stream")
            self.serve_file(path, ctype, rate=SLOW_RATE if name in SLOW_USERS else None)
        finally:
            CONNECTIONS.close(name, cid)

    def timeshift(self, name, password, minutes, start, sid):
        user = self.auth(name, password)
        if not user or user["status"] != "Active":
            return self.send_text("Unauthorised\n", status=401)
        c = LIVE.get(sid)
        if not c:
            return self.send_text("No such channel\n", status=404)
        if not c["tv_archive"]:
            return self.send_text("No archive for this channel\n", status=404)
        try:
            when = dt.datetime.strptime(start, "%Y-%m-%d:%H-%M")
        except ValueError:
            return self.send_text("Bad start time\n", status=400)
        if when > dt.datetime.utcnow() + dt.timedelta(hours=14):
            return self.send_text("Programme has not aired yet\n", status=404)
        cid = CONNECTIONS.open(name, user["max"])
        if not cid:
            return self.send_text("Maximum connections reached\n", status=403)
        try:
            self.stream_ts(c, duration=max(1, minutes) * 60, realtime=False)
        finally:
            CONNECTIONS.close(name, cid)

    def serve_file(self, path, ctype, rate=None):
        """Serves a file with Range support (for download resume and seeking), at most `rate` bytes a second."""
        size = os.path.getsize(path)
        rng = self.headers.get("Range")
        start, end = 0, size - 1
        status = 200
        if rng:
            m = re.match(r"bytes=(\d*)-(\d*)", rng)
            if not m or (m.group(1) == "" and m.group(2) == ""):
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % size)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            if m.group(1) == "":
                start = max(0, size - int(m.group(2)))
            else:
                start = int(m.group(1))
                if m.group(2):
                    end = min(int(m.group(2)), size - 1)
            if start >= size or end < start:
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % size)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            status = 206
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if status == 206:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
        self.end_headers()
        if self.command == "HEAD":
            return
        began = time.monotonic()
        sent = 0
        with open(path, "rb") as fh:
            fh.seek(start)
            remaining = end - start + 1
            while remaining > 0:
                chunk = fh.read(min(256 * 1024, remaining))
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)
                sent += len(chunk)
                if rate:
                    ahead = sent / rate - (time.monotonic() - began)
                    if ahead > 0:
                        time.sleep(ahead)


def main():
    httpd = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    httpd.daemon_threads = True
    print("TSE-S IPTV test server on :%d (media: %s, ffmpeg: %s, users: %s)"
          % (PORT, MEDIA_DIR, "yes" if FFMPEG else "no", ", ".join(USERS)), flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
