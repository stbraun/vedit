#!/bin/sh
# Generates sample movies in Samples/ for development and tests:
#   sample.mov        10 s, 1280x720, 30 fps, H.264 + AAC 440 Hz
#   sample-b.mov       4 s, 1280x720, 30 fps, H.264 + AAC 660 Hz  (same format as sample.mov → lossless join)
#   sample-small.mov   5 s,  640x480, 25 fps, H.264 + AAC 880 Hz, 12 dB quieter  (different format → re-encoded join)
#   sample-portrait.mov 3 s of sample-b.mov tagged with a 90° display rotation (shows as 720x1280)
#   sample.mp4         3 s, 1280x720, 30 fps, H.264 + AAC in an MPEG-4 file (re-muxed from sample-b.mov)
#   photo.jpg          1600x1200 JPEG still
#   logo.png           400x200 PNG, transparent with an opaque yellow box in the middle (200x100)
#   music.m4a          6 s, stereo 44.1 kHz AAC, two-tone chord with tremolo   (background music)
set -eu
cd "$(dirname "$0")/.."
mkdir -p Samples

make() { # out video-source size rate seconds tone [audio-gain]
  ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i "$2=size=$3:rate=$4" \
    -f lavfi -i "sine=frequency=$6:sample_rate=48000" \
    -af "volume=${7:-0dB}" \
    -t "$5" -c:v libx264 -pix_fmt yuv420p -c:a aac -b:a 128k \
    -movflags +faststart "Samples/$1"
  echo "Wrote $(pwd)/Samples/$1"
}

make sample.mov       testsrc2  1280x720 30 10 440
make sample-b.mov     smptehdbars 1280x720 30 4 660
make sample-small.mov testsrc   640x480  25 5  880 -12dB

ffmpeg -hide_banner -loglevel error -y -display_rotation 90 -i Samples/sample-b.mov \
  -c copy -t 3 Samples/sample-portrait.mov
echo "Wrote $(pwd)/Samples/sample-portrait.mov"

ffmpeg -hide_banner -loglevel error -y -i Samples/sample-b.mov -c copy -t 3 -movflags +faststart Samples/sample.mp4
echo "Wrote $(pwd)/Samples/sample.mp4"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "testsrc2=size=1600x1200" -frames:v 1 -q:v 2 Samples/photo.jpg
echo "Wrote $(pwd)/Samples/photo.jpg"
ffmpeg -hide_banner -loglevel error -y \
  -filter_complex "color=c=black@0.0:s=400x200,format=rgba[bg];color=c=yellow:s=200x100,format=rgba[box];[bg][box]overlay=100:50:format=auto" \
  -frames:v 1 Samples/logo.png
echo "Wrote $(pwd)/Samples/logo.png"

ffmpeg -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=220:sample_rate=44100" \
  -f lavfi -i "sine=frequency=330:sample_rate=44100" \
  -filter_complex "[0][1]amix=inputs=2,tremolo=f=2:d=0.6,volume=6dB,pan=stereo|c0=c0|c1=c0" \
  -t 6 -c:a aac -b:a 160k Samples/music.m4a
echo "Wrote $(pwd)/Samples/music.m4a"
