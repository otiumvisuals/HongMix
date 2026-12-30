#!/bin/bash
# Joining recording parts after a crash (mc_concat_files): frames of all parts, duration = sum, audio as long
# as video, decodes cleanly; parts with other streams are refused. mp4 and mov.
set -u
cd "$(dirname "$0")/.."
export HOMEBREW_PREFIX="$(brew --prefix 2>/dev/null || echo /opt/homebrew)"
FFP="$HOMEBREW_PREFIX/opt/ffmpeg-full"; [ -d "$FFP/lib/pkgconfig" ] || FFP="$HOMEBREW_PREFIX/opt/ffmpeg"
export PKG_CONFIG_PATH="$FFP/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
FFMPEG="$FFP/bin/ffmpeg"; [ -x "$FFMPEG" ] || FFMPEG=ffmpeg
FFPROBE="$FFP/bin/ffprobe"; [ -x "$FFPROBE" ] || FFPROBE=ffprobe
W="${TMPDIR:-/tmp}/hm-concat-test"; rm -rf "$W"; mkdir -p "$W"
cat > "$W/main.c" <<'C'
#include "mc_core.h"
#include <stdio.h>
int main(int argc, char **argv) {
    char err[256];
    int r = mc_concat_files((const char *const *)argv + 2, argc - 2, argv[1], err, sizeof err);
    if (r) printf("concat: %s\n", err);
    return r ? 1 : 0;
}
C
cc -std=gnu11 -O2 -ISources/Core "$W/main.c" Sources/Core/mc_concat.c -o "$W/concat" \
  $(pkg-config --cflags --libs libavformat libavcodec libavutil) -Wl,-rpath,$FFP/lib || exit 1
fail=0
check() { if eval "$2"; then echo "  ok    $1"; else echo "  FAIL  $1"; fail=1; fi; }
frames() { "$FFPROBE" -v error -select_streams v -count_frames -show_entries stream=nb_read_frames -of csv=p=0 "$1" | head -1 | tr -d ','; }
dur() { "$FFPROBE" -v error -select_streams "$2" -show_entries stream=duration -of csv=p=0 "$1" | head -1; }
for ext in mp4 mov; do
  echo "== $ext"
  "$FFMPEG" -v error -y -f lavfi -i testsrc2=size=640x360:rate=30 -f lavfi -i sine=frequency=440:sample_rate=48000 -t 3 \
    -c:v libx264 -g 30 -pix_fmt yuv420p -c:a aac -movflags +frag_keyframe+empty_moov "$W/a.$ext"
  "$FFMPEG" -v error -y -f lavfi -i testsrc2=size=640x360:rate=30 -f lavfi -i sine=frequency=880:sample_rate=48000 -t 2 \
    -c:v libx264 -g 30 -pix_fmt yuv420p -c:a aac -movflags +frag_keyframe+empty_moov "$W/b.$ext"
  "$W/concat" "$W/joined.$ext" "$W/a.$ext" "$W/b.$ext"; check "joined without error" "[ $? -eq 0 ]"
  fa=$(frames "$W/a.$ext"); fb=$(frames "$W/b.$ext"); fj=$(frames "$W/joined.$ext")
  check "frames $fa + $fb = $fj" "[ $((fa + fb)) -eq $fj ]"
  vd=$(dur "$W/joined.$ext" v); ad=$(dur "$W/joined.$ext" a)
  check "video $vd s ≈ 5 s" "python3 -c 'import sys; sys.exit(0 if abs($vd-5.0)<0.1 else 1)'"
  check "audio $ad s ≈ video" "python3 -c 'import sys; sys.exit(0 if abs($ad-$vd)<0.1 else 1)'"
  e=$("$FFMPEG" -hide_banner -v error -i "$W/joined.$ext" -f null - 2>&1)
  check "decodes without errors" "[ -z \"\$e\" ]"
done
echo "== a part that stopped normally has a timecode track, the one cut off by the crash has not"
"$FFMPEG" -v error -y -f lavfi -i testsrc2=size=640x360:rate=30 -f lavfi -i sine=frequency=880:sample_rate=48000 -t 2 \
  -c:v libx264 -g 30 -pix_fmt yuv420p -c:a aac -timecode 10:00:00:00 "$W/tc.mov"
check "the test part has a timecode track" "$FFPROBE -v error -show_entries stream=codec_tag_string $W/tc.mov | grep -q tmcd"
"$W/concat" "$W/tcj.mov" "$W/a.mov" "$W/tc.mov"; check "joined without error" "[ $? -eq 0 ]"
e=$("$FFMPEG" -hide_banner -v error -i "$W/tcj.mov" -f null - 2>&1); check "decodes without errors" "[ -z \"\$e\" ]"
vd=$(dur "$W/tcj.mov" v); ad=$(dur "$W/tcj.mov" a); check "audio $ad s ≈ video $vd s" "python3 -c 'import sys; sys.exit(0 if abs($ad-$vd)<0.1 else 1)'"
check "all frames ($(frames "$W/tcj.mov"))" "[ $(($(frames "$W/a.mov") + $(frames "$W/tc.mov"))) -eq $(frames "$W/tcj.mov") ]"
"$W/concat" "$W/tcj2.mov" "$W/tc.mov" "$W/a.mov"; check "the other way round too" "[ $? -eq 0 ]"
echo "== HEVC keeps hvc1 (QuickTime doesn't play hev1)"
"$FFMPEG" -v error -y -f lavfi -i testsrc2=size=640x360:rate=30 -t 1 -c:v libx265 -x265-params log-level=none -pix_fmt yuv420p -tag:v hvc1 "$W/h.mp4"
"$W/concat" "$W/hj.mp4" "$W/h.mp4" "$W/h.mp4"
tag=$("$FFPROBE" -v error -select_streams v -show_entries stream=codec_tag_string -of csv=p=0 "$W/hj.mp4"); check "tag $tag" "[ \"${tag%,}\" = hvc1 ]"
echo "== different streams are refused"
"$FFMPEG" -v error -y -f lavfi -i testsrc2=size=320x180:rate=30 -t 1 -c:v libx264 -pix_fmt yuv420p "$W/c.mp4"
"$W/concat" "$W/bad.mp4" "$W/a.mp4" "$W/c.mp4" > "$W/bad.txt"; rc=$?
check "refused (exit $rc): $(cat "$W/bad.txt")" "[ $rc -ne 0 ]"
[ $fail = 0 ] && echo PASS || { echo FAIL; exit 1; }
