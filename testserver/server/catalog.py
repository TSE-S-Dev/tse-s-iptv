"""Test catalogue for the TSE-S IPTV Xtream mock.

Everything here is free, legal test content: FFmpeg-generated test patterns and, optionally,
Blender open movies (Creative Commons). `python3 -m server.catalog /media` writes catalog.json
after probing the generated files, so the server knows real durations and which files exist.
"""
import json
import os
import subprocess
import sys

LIVE_CATEGORIES = [
    {"category_id": "1", "category_name": "Clocks & News", "parent_id": 0},
    {"category_id": "2", "category_name": "Test Patterns", "parent_id": 0},
    {"category_id": "3", "category_name": "Codec Lab", "parent_id": 0},
]

# source: "generated" = FFmpeg renders a live test pattern with an on-screen clock in real time;
# otherwise a file in /media/live that is looped.
LIVE_CHANNELS = [
    {"stream_id": 101, "num": 1, "name": "TSE-S Clock", "category_id": "1", "epg_channel_id": "clock.tse-s",
     "source": "generated", "pattern": "testsrc2", "tv_archive": 1, "tv_archive_duration": 3, "hls": "live_clock"},
    {"stream_id": 102, "num": 2, "name": "World Clock UTC", "category_id": "1", "epg_channel_id": "utc.tse-s",
     "source": "generated", "pattern": "rgbtestsrc", "tv_archive": 0, "tv_archive_duration": 0, "hls": "live_clock"},
    {"stream_id": 201, "num": 3, "name": "SMPTE Bars HD", "category_id": "2", "epg_channel_id": "bars.tse-s",
     "source": "live_bars.ts", "tv_archive": 1, "tv_archive_duration": 7, "hls": "live_bars"},
    {"stream_id": 202, "num": 4, "name": "Colour Wheel", "category_id": "2", "epg_channel_id": "wheel.tse-s",
     "source": "live_wheel.ts", "tv_archive": 0, "tv_archive_duration": 0, "hls": "live_wheel"},
    {"stream_id": 301, "num": 5, "name": "MPEG-2 1080i (software decode)", "category_id": "3", "epg_channel_id": "mpeg2.tse-s",
     "source": "live_mpeg2_1080i.ts", "tv_archive": 0, "tv_archive_duration": 0, "hls": None},
    {"stream_id": 302, "num": 6, "name": "HEVC 10-bit Channel", "category_id": "3", "epg_channel_id": "hevc.tse-s",
     "source": "live_hevc10.ts", "tv_archive": 1, "tv_archive_duration": 1, "hls": None},
]

VOD_CATEGORIES = [
    {"category_id": "10", "category_name": "Decoder Test Matrix", "parent_id": 0},
    {"category_id": "11", "category_name": "Open Movies", "parent_id": 0},
]

# The decoder test matrix from the plan: H.264, HEVC 10-bit, HDR10, MPEG-2 1080i, VP9 and AV1,
# with AAC, AC-3 and E-AC-3 audio.
FILMS = [
    {"stream_id": 1001, "name": "H.264 + AAC (720p)", "file": "film_h264_aac.mp4", "ext": "mp4", "category_id": "10",
     "video": "h264", "audio": "aac", "rating": "7.2", "plot": "Baseline: H.264 High profile with stereo AAC in MP4."},
    {"stream_id": 1002, "name": "HEVC 10-bit + E-AC-3 5.1", "file": "film_hevc10_eac3.mkv", "ext": "mkv", "category_id": "10",
     "video": "hevc", "audio": "eac3", "rating": "7.8", "plot": "HEVC Main 10 in Matroska with Dolby Digital Plus 5.1."},
    {"stream_id": 1003, "name": "HDR10 HEVC + AAC", "file": "film_hdr10.mp4", "ext": "mp4", "category_id": "10",
     "video": "hevc", "audio": "aac", "rating": "8.1", "plot": "HEVC Main 10, BT.2020, PQ transfer and HDR10 mastering metadata."},
    {"stream_id": 1004, "name": "MPEG-2 1080i + AC-3", "file": "film_mpeg2_1080i_ac3.ts", "ext": "ts", "category_id": "10",
     "video": "mpeg2video", "audio": "ac3", "rating": "6.4", "plot": "Interlaced broadcast-style MPEG-2 in MPEG-TS: needs deinterlacing and software decoding."},
    {"stream_id": 1005, "name": "VP9 + AC-3", "file": "film_vp9_ac3.mkv", "ext": "mkv", "category_id": "10",
     "video": "vp9", "audio": "ac3", "rating": "6.9", "plot": "VP9 in Matroska. Auto sends this to software decoding."},
    {"stream_id": 1006, "name": "AV1 + AAC", "file": "film_av1_aac.mkv", "ext": "mkv", "category_id": "10",
     "video": "av1", "audio": "aac", "rating": "7.0", "plot": "AV1 in Matroska. Software decode until an Apple TV ships with an AV1 decoder."},
    {"stream_id": 1007, "name": "H.264 + AAC (MKV)", "file": "film_h264_aac.mkv", "ext": "mkv", "category_id": "10",
     "video": "h264", "audio": "aac", "rating": "7.1", "plot": "The most common provider film: H.264 with B-frames and AAC in Matroska."},
    {"stream_id": 1008, "name": "H.264 + AC-3 (MKV)", "file": "film_h264_ac3.mkv", "ext": "mkv", "category_id": "10",
     "video": "h264", "audio": "ac3", "rating": "7.0", "plot": "H.264 with Dolby Digital in Matroska."},
    {"stream_id": 1009, "name": "Ten Languages (MKV)", "file": "film_languages.mkv", "ext": "mkv", "category_id": "10",
     "video": "h264", "audio": "aac", "rating": "6.8",
     "plot": "H.264 with ten audio languages and ten subtitle tracks: the player's track lists have to scroll."},
    {"stream_id": 1010, "name": "H.264 High 10 (10-bit)", "file": "film_h264_10bit.mp4", "ext": "mp4", "category_id": "10",
     "video": "h264", "audio": "aac", "rating": "6.5",
     "plot": "10-bit H.264, common in anime releases. Apple's player plays only its sound."},
    {"stream_id": 1011, "name": "HEVC hev1 (MP4)", "file": "film_hevc_hev1.mp4", "ext": "mp4", "category_id": "10",
     "video": "hevc", "audio": "aac", "rating": "6.6",
     "plot": "10-bit HEVC in MP4 labelled hev1 rather than hvc1, parameter sets repeated in the stream. Apple's player refuses the label: the app serves it relabelled."},
    {"stream_id": 1012, "name": "Three Minutes", "file": "film_three_minutes.mp4", "ext": "mp4", "category_id": "10",
     "video": "h264", "audio": "aac", "rating": "6.0",
     "plot": "Three minutes of H.264: long enough to stop part-way and resume from Continue Watching."},
    {"stream_id": 1101, "name": "Big Buck Bunny", "file": "bbb.mp4", "ext": "mp4", "category_id": "11",
     "video": "h264", "audio": "aac", "rating": "8.0", "optional": True,
     "plot": "Blender Foundation open movie (CC BY 3.0). Only present when the media script runs with FETCH_BLENDER=1."},
]

SERIES_CATEGORIES = [{"category_id": "20", "category_name": "Test Card Tales", "parent_id": 0}]

SERIES = [
    {"series_id": 5001, "name": "Test Card Tales", "category_id": "20", "rating": "7.5",
     "plot": "A short series of generated episodes for testing seasons, resume points and downloads.",
     "seasons": {1: 3, 2: 2}},
]


def episode_id(series_id, season, episode):
    return series_id * 100 + season * 10 + episode


def episode_file(series_id, season, episode):
    return "series_%d_s%02de%02d.mp4" % (series_id, season, episode)


def probe_duration(path):
    try:
        out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "default=nw=1:nk=1", path],
                             capture_output=True, text=True, timeout=30)
        return int(float(out.stdout.strip()))
    except Exception:
        return 0


def build(media_dir):
    films = []
    for f in FILMS:
        path = os.path.join(media_dir, "vod", f["file"])
        entry = dict(f)
        entry["available"] = os.path.exists(path)
        entry["duration_secs"] = probe_duration(path) if entry["available"] else 0
        films.append(entry)
    episodes = {}
    for s in SERIES:
        for season, count in s["seasons"].items():
            for e in range(1, count + 1):
                eid = episode_id(s["series_id"], season, e)
                path = os.path.join(media_dir, "vod", episode_file(s["series_id"], season, e))
                episodes[str(eid)] = {"duration_secs": probe_duration(path) if os.path.exists(path) else 0,
                                      "available": os.path.exists(path)}
    live = []
    for c in LIVE_CHANNELS:
        entry = dict(c)
        if c["source"] != "generated":
            entry["available"] = os.path.exists(os.path.join(media_dir, "live", c["source"]))
        else:
            entry["available"] = True
        live.append(entry)
    return {"live": live, "films": films, "episodes": episodes}


if __name__ == "__main__":
    media = sys.argv[1] if len(sys.argv) > 1 else "/media"
    data = build(media)
    with open(os.path.join(media, "catalog.json"), "w") as fh:
        json.dump(data, fh, indent=2)
    print("catalog.json written: %d live, %d films (%d available), %d episodes"
          % (len(data["live"]), len(data["films"]), sum(1 for f in data["films"] if f["available"]), len(data["episodes"])))
