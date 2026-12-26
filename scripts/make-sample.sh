#!/bin/sh
# Generates sample movies in Samples/ for development and tests:
#   sample.mov        10 s, 1280x720, 30 fps, H.264 + AAC 440 Hz
#   sample-b.mov       4 s, 1280x720, 30 fps, H.264 + AAC 660 Hz  (same format as sample.mov → lossless join)
#   sample-small.mov   5 s,  640x480, 25 fps, H.264 + AAC 880 Hz  (different format → re-encoded join)
set -eu
cd "$(dirname "$0")/.."
mkdir -p Samples

make() { # out video-source size rate seconds tone
  ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i "$2=size=$3:rate=$4" \
    -f lavfi -i "sine=frequency=$6:sample_rate=48000" \
    -t "$5" -c:v libx264 -pix_fmt yuv420p -c:a aac -b:a 128k \
    -movflags +faststart "Samples/$1"
  echo "Wrote $(pwd)/Samples/$1"
}

make sample.mov       testsrc2  1280x720 30 10 440
make sample-b.mov     smptehdbars 1280x720 30 4 660
make sample-small.mov testsrc   640x480  25 5  880
