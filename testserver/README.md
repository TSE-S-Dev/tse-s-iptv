# TSE-S IPTV test server

An Xtream Codes–compatible provider filled with free, legal test content. Developers, the automated
tests, CI and App Review all use it, so everyone sees the same provider.

```sh
cd testserver
docker compose up                    # http://localhost:8080, login demo / demo
docker compose --profile faults up   # also Toxiproxy on :8081 for bad-network tests
```

The first start runs `media-init`, which uses FFmpeg to generate the test videos into a Docker volume
(about a minute). Set `FETCH_BLENDER=1` to also download Big Buck Bunny (Creative Commons).

It also draws artwork with FFmpeg (`server/art.py`): film posters, a series cover, backdrops and channel logos,
served from `/images/` and linked in `stream_icon`, `cover`, `movie_image`, `backdrop_path` and the M3U's
`tvg-logo`. To remake it after a change: `docker compose run --rm -e FORCE=1 --entrypoint python3 media-init -m server.art /media`.

A real Apple TV uses your Mac's address, for example `http://dev-mac.local:8080`.

## Without Docker

The server is standard-library Python 3.9+ and only needs `ffmpeg` on the PATH for live channels:

```sh
MEDIA_DIR=media-out media/generate.sh             # once
MEDIA_DIR=media-out python3 -m server.app         # http://localhost:8080
```

## Logins

| User | Password | Connections | Notes |
| --- | --- | --- | --- |
| `demo` | `demo` | 4 | Everyday testing |
| `limited` | `limited` | 1 | Tests the "connection limit reached" path |
| `slow` | `slow` | 4 | Films and episodes download at 8 MB/s (`SLOW_RATE`), so download progress shows |
| `expired` | `expired` | 1 | Account status `Expired` |

Change them with `XTREAM_USERS="user:pass:max[:status],…"`.

## Content

- **Live** (endless `.ts` and HLS `.m3u8`): TSE-S Clock and World Clock UTC (catch-up, 3 days), SMPTE
  Bars HD, Colour Wheel, MPEG-2 1080i (software decode) and HEVC 10-bit.
- **Films**, covering the decoder matrix: H.264 + AAC, HEVC 10-bit + E-AC-3 5.1 (MKV), HDR10, MPEG-2 1080i
  + AC-3 (TS), VP9 + AC-3 and AV1 + AAC.
- **Series**: *Test Card Tales*, two seasons.
- **Guide**: generated programmes for every channel, via `get_short_epg`, `get_simple_data_table` and `xmltv.php`.

## Endpoints

`player_api.php` (every action the app uses), `xmltv.php`, `get.php`, `/live/U/P/{id}.ts|.m3u8`,
`/movie/U/P/{id}.{ext}` and `/series/U/P/{id}.{ext}` (with Range support), `/timeshift/U/P/{min}/{YYYY-MM-DD:HH-MM}/{id}.ts`
and `/health`.

## Contract tests

```sh
BASE_URL=http://localhost:8080 python3 -m unittest discover -s tests -v
```

## Bad networks (Toxiproxy)

With the `faults` profile, point the app at `http://localhost:8081` and add toxics through the API on `:8474`:

```sh
curl -s -XPOST localhost:8474/proxies/xtream/toxics -d '{"type":"latency","attributes":{"latency":800,"jitter":300}}'
curl -s -XPOST localhost:8474/proxies/xtream/toxics -d '{"type":"timeout","attributes":{"timeout":4000}}'
curl -s -XDELETE localhost:8474/proxies/xtream/toxics/timeout_downstream
```

## App Review

`review/` holds a self-contained installer that puts this server on a Linux machine for Apple's App
Review only, at **https://iptv-review.thesoftwareengineer.cloud**. Build it, copy it over and run it:

```sh
testserver/review/build-installer.sh         # → testserver/review/dist/tse-s-review-installer.sh
scp testserver/review/dist/tse-s-review-installer.sh server:
ssh server sudo bash tse-s-review-installer.sh install
```

- With no options it serves HTTPS on ports 80 and 443 for `iptv-review.thesoftwareengineer.cloud`. Caddy
  gets and renews the Let's Encrypt certificate itself, so certbot isn't needed. The DNS record must point
  at the machine first.
- **The machine already runs a web server on 80/443** (nginx or Apache, with certbot): use
  `--proxy-port 8090`. The server then listens on `127.0.0.1:8090` only, and the installer writes
  `nginx-site.conf` and `apache-site.conf` for the domain into its folder and prints the steps to enable
  one and run `certbot --nginx -d iptv-review.thesoftwareengineer.cloud`. It doesn't edit the web
  server's config itself.
- `--domain NAME` uses another name (with either HTTPS mode). `--http-port PORT [--host NAME]` serves plain
  HTTP on one public port instead. The app allows HTTP providers.
- Optional: `--user`, `--password` (otherwise 20 random characters), `--dir` (default
  `/opt/tse-s-review`), `--no-film` (skip Big Buck Bunny) and `--yes`.
- `status` shows the address and login, `logs` follows the logs, and `uninstall` removes it. Running
  `install` again updates the server and keeps the login.

**Docker.** If Docker Engine or its Compose plugin is missing, the installer adds Docker's package
repository (download.docker.com), installs them and starts the service. This works on Ubuntu, Debian,
Fedora, RHEL, CentOS Stream, Rocky and AlmaLinux (`install-docker` does just this step). A working Docker is
left exactly as it is. `uninstall --remove-docker` also removes a Docker that the installer installed, and
keeps it if anything else is using it.

Apart from Docker, it touches nothing else on the machine. It never edits the firewall, cron or users,
touches other containers or prunes anything. Its files live in one folder, and its Docker objects belong to
the compose project `tse-s-review`. It won't start if a port it needs is in use or if the folder holds
anything it didn't make. Only the review login exists, because the server is public; `demo`, `limited` and
`expired` are for local use.

When it finishes, it prints the login and review notes to paste into App Store Connect › App Review
Information (turn on **Sign-in required**). Check live, films, series and catch-up on a real Apple TV
before you submit, and keep the server running until the app is approved and through later reviews.

Behind Caddy, `TRUST_PROXY=1` makes the server report `https` and the public host in `server_info` and in
`get.php` playlists.
