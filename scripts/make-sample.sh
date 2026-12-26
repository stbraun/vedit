#!/bin/sh
# Generates Samples/sample.mov (10 s, 1280x720, 30 fps, H.264 + AAC 440 Hz tone) for development and tests.
set -eu
cd "$(dirname "$0")/.."
mkdir -p Samples
ffmpeg -hide_banner -loglevel error -y \
  -f lavfi -i "testsrc2=size=1280x720:rate=30" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000" \
  -t 10 -c:v libx264 -pix_fmt yuv420p -c:a aac -b:a 128k \
  -movflags +faststart Samples/sample.mov
echo "Wrote $(pwd)/Samples/sample.mov"
