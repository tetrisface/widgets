#!/usr/bin/env bash
# Picture + sound into the two deliverables: a 1080p master and a 720p cut under Discord's 10 MB.
set -euo pipefail
cd "$(dirname "$0")/build"
ffmpeg -hide_banner -loglevel error -y -i picture.mkv -i audio.wav -c:v libx264 -preset slow -crf 17 -pix_fmt yuv420p \
	-c:a aac -b:a 192k -movflags +faststart -shortest twts_trailer_1080p.mp4
VIDEO_KBPS=${1:-1085}
ffmpeg -hide_banner -loglevel error -y -i picture.mkv -vf "scale=1280:720:flags=lanczos" -c:v libx264 -preset veryslow -b:v ${VIDEO_KBPS}k \
	-pix_fmt yuv420p -pass 1 -passlogfile pass -an -f null -
ffmpeg -hide_banner -loglevel error -y -i picture.mkv -i audio.wav -vf "scale=1280:720:flags=lanczos" -c:v libx264 -preset veryslow -b:v ${VIDEO_KBPS}k \
	-pix_fmt yuv420p -pass 2 -passlogfile pass -c:a aac -b:a 112k -movflags +faststart -shortest twts_trailer_discord.mp4
rm -f pass-0.log pass-0.log.mbtree
ls -la twts_trailer_1080p.mp4 twts_trailer_discord.mp4 | awk '{printf "%s  %.2f MB\n", $9, $5 / 1048576}'
