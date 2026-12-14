#!/usr/bin/env bash
# Contact sheet of build/preview/t_*.png: sheet.sh <out.png> [columns] [tile width]
cd "$(dirname "$0")/build/preview" || exit 1
rm -f seq_*.png; i=0
for f in t_*.png; do cp "$f" "seq_$i.png"; i=$((i+1)); done
cols=${2:-3}; rows=$(( (i + cols - 1) / cols ))
ffmpeg -hide_banner -loglevel error -y -i seq_%d.png -vf "scale=${3:-640}:-1,tile=${cols}x${rows}" -frames:v 1 "../$1"
rm -f seq_*.png
