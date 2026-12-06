#!/usr/bin/env bash
# Generates the test media for the TSE-S IPTV test server into $MEDIA_DIR (default /media).
# Everything is made by FFmpeg from test sources, so it is free to use and redistribute.
# Set FETCH_BLENDER=1 to also download Big Buck Bunny (Blender Foundation, CC BY 3.0).
# Set FORCE=1 to regenerate files that already exist. DURATION sets the film length in seconds.
set -uo pipefail
export SVT_LOG=1  # quieten SVT-AV1

MEDIA_DIR="${MEDIA_DIR:-/media}"
DURATION="${DURATION:-30}"
FONT="/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
mkdir -p "$MEDIA_DIR/live" "$MEDIA_DIR/vod" "$MEDIA_DIR/hls"
FF=(ffmpeg -hide_banner -loglevel error -y -nostdin)

have_drawtext=0
if [ -f "$FONT" ] && ffmpeg -hide_banner -filters 2>/dev/null | grep -q drawtext; then have_drawtext=1; fi

label() {  # label "TEXT" -> a -vf filter that burns in a caption (or nothing if drawtext is missing)
  if [ "$have_drawtext" = 1 ]; then
    echo "drawtext=fontfile=$FONT:text='$1':x=40:y=h-90:fontsize=40:fontcolor=white:box=1:boxcolor=black@0.6,drawtext=fontfile=$FONT:text='%{pts\\:hms}':x=w-260:y=40:fontsize=36:fontcolor=white:box=1:boxcolor=black@0.6"
  else
    echo "null"
  fi
}

make() {  # make OUTPUT ffmpeg-args...
  local out="$1"; shift
  if [ -s "$out" ] && [ "${FORCE:-0}" != 1 ]; then echo "  exists  $(basename "$out")"; return 0; fi
  if "${FF[@]}" "$@" "$out"; then echo "  made    $(basename "$out")"; else echo "  SKIPPED $(basename "$out") (encoder missing?)"; rm -f "$out"; fi
}

SRC720=(-f lavfi -i "testsrc2=size=1280x720:rate=25")
TONE=(-f lavfi -i "sine=frequency=440:sample_rate=48000")
TONE51=(-f lavfi -i "sine=frequency=440:sample_rate=48000" -filter_complex "[1:a]pan=5.1|FL=c0|FR=c0|FC=c0|LFE=c0|BL=c0|BR=c0[a]")

echo "Films (decoder test matrix)"
make "$MEDIA_DIR/vod/film_h264_aac.mp4" "${SRC720[@]}" "${TONE[@]}" -t "$DURATION" -vf "$(label 'H.264 + AAC')" \
  -c:v libx264 -profile:v high -pix_fmt yuv420p -preset veryfast -g 50 -c:a aac -b:a 128k -movflags +faststart
make "$MEDIA_DIR/vod/film_hevc10_eac3.mkv" "${SRC720[@]}" "${TONE51[@]}" -map 0:v -map "[a]" -t "$DURATION" -vf "$(label 'HEVC 10-bit + E-AC-3 5.1')" \
  -c:v libx265 -pix_fmt yuv420p10le -preset ultrafast -x265-params log-level=error -c:a eac3 -b:a 384k
make "$MEDIA_DIR/vod/film_h264_aac.mkv" "${SRC720[@]}" "${TONE[@]}" -t "$DURATION" -vf "$(label 'H.264 + AAC (MKV)')" \
  -c:v libx264 -profile:v high -bf 3 -pix_fmt yuv420p -preset veryfast -g 50 -c:a aac -b:a 128k
make "$MEDIA_DIR/vod/film_h264_ac3.mkv" "${SRC720[@]}" "${TONE[@]}" -t "$DURATION" -vf "$(label 'H.264 + AC-3 (MKV)')" \
  -c:v libx264 -pix_fmt yuv420p -preset veryfast -g 50 -c:a ac3 -b:a 192k
make "$MEDIA_DIR/vod/film_hdr10.mp4" -f lavfi -i "smptehdbars=size=1280x720:rate=25" "${TONE[@]}" -t "$DURATION" -vf "$(label 'HDR10 HEVC')" \
  -c:v libx265 -tag:v hvc1 -pix_fmt yuv420p10le -preset ultrafast \
  -x265-params "log-level=error:hdr10=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400" \
  -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc -c:a aac -b:a 128k -movflags +faststart
make "$MEDIA_DIR/vod/film_mpeg2_1080i_ac3.ts" -f lavfi -i "testsrc2=size=1920x1080:rate=25" "${TONE[@]}" -t "$DURATION" -vf "$(label 'MPEG-2 1080i + AC-3'),interlace" \
  -c:v mpeg2video -b:v 8M -flags +ilme+ildct -field_order tt -c:a ac3 -b:a 192k -f mpegts
make "$MEDIA_DIR/vod/film_vp9_ac3.mkv" "${SRC720[@]}" "${TONE[@]}" -t "$DURATION" -vf "$(label 'VP9 + AC-3')" \
  -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 2M -c:a ac3 -b:a 192k
make "$MEDIA_DIR/vod/film_av1_aac.mkv" -f lavfi -i "testsrc2=size=640x360:rate=25" "${TONE[@]}" -t 10 -vf "$(label 'AV1 + AAC')" \
  -c:v libsvtav1 -preset 12 -c:a aac -b:a 128k \
  || true

# Picture Apple's player can't show (it plays the sound over black): 10-bit H.264, and HEVC tagged hev1 in MP4.
make "$MEDIA_DIR/vod/film_h264_10bit.mp4" "${SRC720[@]}" "${TONE[@]}" -t "$DURATION" -vf "$(label 'H.264 High 10')" \
  -c:v libx264 -profile:v high10 -pix_fmt yuv420p10le -preset veryfast -g 50 -c:a aac -b:a 128k -movflags +faststart
make "$MEDIA_DIR/vod/film_hevc_hev1.mp4" "${SRC720[@]}" "${TONE[@]}" -t "$DURATION" -vf "$(label 'HEVC hev1 in MP4')" \
  -c:v libx265 -tag:v hev1 -pix_fmt yuv420p10le -preset ultrafast -x265-params log-level=error:repeat-headers=1 -c:a aac -b:a 128k -movflags +faststart

# Long enough to resume (Continue Watching keeps films stopped after 30 s and before the end).
make "$MEDIA_DIR/vod/film_three_minutes.mp4" "${SRC720[@]}" "${TONE[@]}" -t 180 -vf "$(label 'Three minutes')" \
  -c:v libx264 -pix_fmt yuv420p -preset ultrafast -g 50 -c:a aac -b:a 96k -movflags +faststart

# Many audio languages and subtitles, as some providers' films have: the player's track lists must scroll.
LANGS=(eng fra deu spa ita nld por swe pol tur)
if [ ! -s "$MEDIA_DIR/vod/film_languages.mkv" ] || [ "${FORCE:-0}" = 1 ]; then
  subs=$(mktemp -d)
  args=("${SRC720[@]}")
  for i in "${!LANGS[@]}"; do args+=(-f lavfi -i "sine=frequency=$((330 + i * 55)):sample_rate=48000"); done
  for i in "${!LANGS[@]}"; do
    printf '1\n00:00:00,000 --> 00:%02d:00,000\nSubtitles: %s\n' $(( (DURATION + 59) / 60 )) "${LANGS[$i]}" > "$subs/$i.srt"
    args+=(-i "$subs/$i.srt")
  done
  n=${#LANGS[@]}
  maps=(-map 0:v)
  for i in "${!LANGS[@]}"; do maps+=(-map "$((i + 1)):a" -metadata:s:a:$i "language=${LANGS[$i]}"); done
  for i in "${!LANGS[@]}"; do maps+=(-map "$((i + 1 + n)):s" -metadata:s:s:$i "language=${LANGS[$i]}"); done
  make "$MEDIA_DIR/vod/film_languages.mkv" "${args[@]}" "${maps[@]}" -t "$DURATION" -vf "$(label 'Ten languages')" \
    -c:v libx264 -pix_fmt yuv420p -preset veryfast -g 50 -c:a aac -b:a 96k -c:s srt
  rm -rf "$subs"
fi

if [ ! -s "$MEDIA_DIR/vod/film_av1_aac.mkv" ]; then
  make "$MEDIA_DIR/vod/film_av1_aac.mkv" -f lavfi -i "testsrc2=size=640x360:rate=25" "${TONE[@]}" -t 10 -vf "$(label 'AV1 + AAC')" \
    -c:v libaom-av1 -cpu-used 8 -row-mt 1 -b:v 1M -c:a aac -b:a 128k
fi

echo "Series episodes"
for ep in "1 1" "1 2" "1 3" "2 1" "2 2"; do
  set -- $ep
  name=$(printf "series_5001_s%02de%02d.mp4" "$1" "$2")
  make "$MEDIA_DIR/vod/$name" -f lavfi -i "testsrc=size=1280x720:rate=25" "${TONE[@]}" -t 20 \
    -vf "$(label "$(printf 'Test Card Tales S%02dE%02d' "$1" "$2")")" -c:v libx264 -pix_fmt yuv420p -preset veryfast -c:a aac -movflags +faststart
done

echo "Live channel loops"
make "$MEDIA_DIR/live/live_bars.ts" -f lavfi -i "smptehdbars=size=1280x720:rate=25" "${TONE[@]}" -t 60 -vf "$(label 'SMPTE Bars HD')" \
  -c:v libx264 -pix_fmt yuv420p -preset veryfast -g 50 -c:a aac -f mpegts
make "$MEDIA_DIR/live/live_wheel.ts" -f lavfi -i "testsrc2=size=1280x720:rate=25,hue=H=2*PI*t/20" "${TONE[@]}" -t 60 -vf "$(label 'Colour Wheel')" \
  -c:v libx264 -pix_fmt yuv420p -preset veryfast -g 50 -c:a aac -f mpegts
make "$MEDIA_DIR/live/live_mpeg2_1080i.ts" -f lavfi -i "testsrc2=size=1920x1080:rate=25" "${TONE[@]}" -t 30 -vf "$(label 'MPEG-2 1080i Live'),interlace" \
  -c:v mpeg2video -b:v 8M -flags +ilme+ildct -field_order tt -c:a mp2 -b:a 192k -f mpegts
make "$MEDIA_DIR/live/live_hevc10.ts" "${SRC720[@]}" "${TONE[@]}" -t 30 -vf "$(label 'HEVC 10-bit Live')" \
  -c:v libx265 -pix_fmt yuv420p10le -preset ultrafast -x265-params log-level=error:keyint=50 -c:a aac -f mpegts

echo "HLS segment loops (served as a sliding live window)"
hls() {  # hls NAME INPUT-ARGS...
  local name="$1"; shift
  local dir="$MEDIA_DIR/hls/$name"
  if [ -s "$dir/seg_000.ts" ] && [ "${FORCE:-0}" != 1 ]; then echo "  exists  hls/$name"; return 0; fi
  rm -rf "$dir"; mkdir -p "$dir"
  if "${FF[@]}" "$@" -f hls -hls_time 6 -hls_list_size 0 -hls_segment_filename "$dir/seg_%03d.ts" "$dir/index.m3u8"; then
    echo "  made    hls/$name"
  else
    echo "  SKIPPED hls/$name"
  fi
}
hls live_clock -f lavfi -i "testsrc2=size=1280x720:rate=25" "${TONE[@]}" -t 60 -vf "$(label 'TSE-S Clock (HLS)')" \
  -c:v libx264 -pix_fmt yuv420p -preset veryfast -g 150 -keyint_min 150 -sc_threshold 0 -c:a aac
hls live_bars -i "$MEDIA_DIR/live/live_bars.ts" -c:v libx264 -pix_fmt yuv420p -preset veryfast -g 150 -keyint_min 150 -sc_threshold 0 -c:a aac
hls live_wheel -i "$MEDIA_DIR/live/live_wheel.ts" -c:v libx264 -pix_fmt yuv420p -preset veryfast -g 150 -keyint_min 150 -sc_threshold 0 -c:a aac

if [ "${FETCH_BLENDER:-0}" = 1 ] && [ ! -s "$MEDIA_DIR/vod/bbb.mp4" ]; then
  echo "Big Buck Bunny (Blender Foundation, CC BY 3.0)"
  curl -fL --retry 3 -o "$MEDIA_DIR/vod/bbb.mp4" \
    "https://download.blender.org/peach/bigbuckbunny_movies/BigBuckBunny_320x180.mp4" || rm -f "$MEDIA_DIR/vod/bbb.mp4"
fi

echo "Artwork (posters, backdrops and channel logos)"
python3 -m server.art "$MEDIA_DIR" || echo "  SKIPPED artwork"

echo "Writing catalog.json"
python3 -m server.catalog "$MEDIA_DIR"
